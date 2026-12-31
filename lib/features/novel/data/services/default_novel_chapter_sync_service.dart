import 'dart:async';
import 'dart:developer' as developer;
import 'dart:isolate';

import 'package:yuri300/app/startup/crash_reporting.dart';
import 'package:yuri300/app/startup/udp_log_broadcaster.dart';
import 'package:yuri300/features/library_shared/domain/models/library_models.dart';
import 'package:yuri300/features/library_shared/domain/services/library_shelf_refresh_bus.dart';
import 'package:yuri300/features/novel/data/x300_pipeline/x300_novel_episode_composer.dart';
import 'package:yuri300/features/novel/domain/models/novel_chapter_sync_models.dart';
import 'package:yuri300/features/novel/domain/models/novel_source_models.dart';
import 'package:yuri300/features/novel/domain/models/novel_thread_models.dart';
import 'package:yuri300/features/novel/domain/repositories/novel_chapter_sync_repository.dart';
import 'package:yuri300/features/novel/domain/repositories/novel_source_state_repository.dart';
import 'package:yuri300/features/novel/domain/services/novel_chapter_directory_planner.dart';
import 'package:yuri300/features/novel/domain/services/novel_chapter_sync_service.dart';
import 'package:yuri300/features/novel/domain/services/novel_episode_composer.dart';
import 'package:yuri300/features/novel/domain/services/novel_external_chapter_gateway.dart';
import 'package:yuri300/features/novel/domain/services/novel_sync_request_governor.dart';
import 'package:content_title_core/content_title_core.dart';
import 'package:yamibo_forum_client/yamibo_forum_client_contracts.dart';

typedef NovelChapterSyncClock = DateTime Function();
typedef NovelChapterSyncRunIdFactory = String Function(
  String novelId,
  DateTime startedAt,
);

class DefaultNovelChapterSyncService implements NovelChapterSyncService {
  DefaultNovelChapterSyncService({
    required NovelThreadGateway threadGateway,
    required NovelSyncRequestGovernor governor,
    required NovelEpisodeComposer episodeComposer,
    required NovelTitleSanitizer titleSanitizer,
    required NovelChapterSyncRepository repository,
    required NovelSourceStateRepository sourceStateRepository,
    NovelChapterDirectoryPlanner? directoryPlanner,
    NovelExternalChapterGateway? externalChapterGateway,
    LibraryShelfRefreshBus? shelfRefreshBus,
    NovelChapterSyncClock? clock,
    NovelChapterSyncRunIdFactory? runIdFactory,
    this.maxAuthorPages = 200,
    this.primaryChapterPoolSize = 8,
    this.primaryChapterStagger = const Duration(milliseconds: 15),
    this.directoryBudget = const Duration(seconds: 120),
    Future<void> Function(Duration duration)? primaryDelay,
  }) : _threadGateway = threadGateway,
       _governor = governor,
       _episodeComposer = episodeComposer,
       _directoryPlanner = directoryPlanner,
       _externalChapterGateway = externalChapterGateway,
       _titleSanitizer = titleSanitizer,
       _repository = repository,
       _sourceStateRepository = sourceStateRepository,
       _shelfRefreshBus = shelfRefreshBus,
       _clock = clock ?? DateTime.now,
       _runIdFactory = runIdFactory ?? _defaultRunId,
       _primaryDelay = primaryDelay ?? Future<void>.delayed;

  final NovelThreadGateway _threadGateway;
  final NovelSyncRequestGovernor _governor;
  final NovelEpisodeComposer _episodeComposer;
  final NovelChapterDirectoryPlanner? _directoryPlanner;
  final NovelExternalChapterGateway? _externalChapterGateway;
  final NovelTitleSanitizer _titleSanitizer;
  final NovelChapterSyncRepository _repository;
  final NovelSourceStateRepository _sourceStateRepository;
  final LibraryShelfRefreshBus? _shelfRefreshBus;
  final NovelChapterSyncClock _clock;
  final NovelChapterSyncRunIdFactory _runIdFactory;

  /// Defensive page cap for the author-floor crawl. 200 pages x 200 posts is
  /// far beyond any real novel thread. Bounding it keeps a mis-reporting
  /// `hasMore` (or a pagination loop) from turning the governed crawl into a
  /// multi-hour spin: the old 10000-page cap ran ~2h at the 700ms governor
  /// cadence before the classified error could surface.
  final int maxAuthorPages;

  /// Application-layer cap for the mobile-HTML first-page discovery. The
  /// transport already carries connect/receive timeouts, but a slow or
  /// WAF-challenged mobile viewthread must not stack them ahead of the
  /// proven author-API probe; exceeding this cap degrades straight to it.
  static const Duration _htmlFirstPageTimeout = Duration(seconds: 15);

  /// 300X fires directory chapter requests with no artificial cooldown.
  /// Yuri300 keeps a small staggered pool so a long directory does not burst
  /// into the WAF, while the 700ms governor stays reserved for the legacy
  /// author-crawl path. Values below 1 are clamped to 1.
  final int primaryChapterPoolSize;
  final Duration primaryChapterStagger;

  /// Wall-clock budget for the external-directory reference loop. A broken
  /// directory (WAF, login wall, mass dead links) would otherwise wait for
  /// every reference's transport timeout; exhausting the budget marks the
  /// unprocessed references failed and lets the coverage check below fall
  /// back to the author-floor crawl instead of stalling the whole run.
  final Duration directoryBudget;
  final Future<void> Function(Duration duration) _primaryDelay;

  final Map<String, Future<NovelChapterSyncResult>> _inflight =
      <String, Future<NovelChapterSyncResult>>{};
  final Map<String, StreamController<NovelChapterSyncProgress>>
  _progressControllers = <String, StreamController<NovelChapterSyncProgress>>{};

  /// 全局串行闸门：同一时刻只允许一本小说真正执行同步（网络抓取、HTML 解析、
  /// 章节切分、落库）。预同步队列、详情页水合、更新刷新会从多个入口同时触发
  /// 同步，旧实现允许它们并行，手机端叠加成主线程长阻塞、SQLite 事务争用与
  /// 内存峰值——目录刷出来之后整机卡死、无法操作、随后闪退的主要来源。
  /// 这里用 FIFO 闸门把真正的工作串起来：后到的请求原地排队等待，不丢请求，
  /// 并且仍挂在调用方返回的 Future 上。
  Future<void> _serialGate = Future<void>.value();
  int _queuedCount = 0;
  final _ComposeWorker _composeWorker = _ComposeWorker();

  @override
  bool hasActiveRun(String novelId) => _inflight.containsKey(novelId.trim());

  @override
  Stream<NovelChapterSyncProgress> watchProgress(String novelId) {
    return _progressController(novelId.trim()).stream;
  }

  @override
  Future<NovelChapterSyncResult> synchronize(NovelChapterSyncRequest request) {
    final novelId = _requireText(request.novelId, 'request.novelId');
    final existing = _inflight[novelId];
    if (existing != null) {
      return existing;
    }
    final run = _scheduleSerial(request);
    _inflight[novelId] = run;
    unawaited(
      run.then<void>(
        (_) {
          _removeInflight(novelId, run);
          UdpLogBroadcaster.broadcast(
            'sync',
            'end novel=$novelId ok inflight=${_inflight.length}',
          );
        },
        onError: (Object error, StackTrace stack) {
          _removeInflight(novelId, run);
          UdpLogBroadcaster.broadcast(
            'sync',
            'end novel=$novelId error=$error inflight=${_inflight.length}',
          );
        },
      ),
    );
    return run;
  }

  Future<NovelChapterSyncResult> _scheduleSerial(
    NovelChapterSyncRequest request,
  ) {
    final previous = _serialGate;
    final latch = Completer<void>();
    _serialGate = latch.future;
    _queuedCount++;
    UdpLogBroadcaster.broadcast(
      'sync',
      'queued novel=${request.novelId} mode=${request.mode.name} '
          'queued=$_queuedCount inflight=${_inflight.length}',
    );
    return () async {
      try {
        await previous;
      } catch (_) {
        // 前一个同步失败不影响后续排队者。
      }
      _queuedCount--;
      try {
        return await _run(request);
      } finally {
        latch.complete();
      }
    }();
  }

  Future<NovelChapterSyncResult> _run(NovelChapterSyncRequest request) async {
    final novelId = _requireText(request.novelId, 'request.novelId');
    final tid = _requireText(request.tid, 'request.tid');
    final publisherId = _requireText(
      request.publisherId,
      'request.publisherId',
    );
    final persistedCheckpoint = _validatedCheckpoint(
      request: request,
      novelId: novelId,
      publisherId: publisherId,
    );
    final startedAt = _clock();
    final runId = _runIdFactory(novelId, startedAt);
    var page = request.mode == NovelChapterSyncMode.incremental
        ? persistedCheckpoint!.lastCompletedAuthorPage
        : 1;
    var fetchedPages = 0;
    var acceptedCount = 0;
    var totalPages = page;
    var lastSeenPid = persistedCheckpoint?.lastSeenPid;
    String? sourceTitle;
    var runBegan = false;
    final seenPids = <String>{};
    final stagedEpisodeIds = <String>{};
    CrashReporting.breadcrumb(
      'sync',
      'start novel=$novelId tid=$tid mode=${request.mode.name} page=$page',
    );

    _emit(
      NovelChapterSyncProgress(
        runId: runId,
        novelId: novelId,
        mode: request.mode,
        phase: NovelChapterSyncPhase.preparing,
      ),
    );

    try {
      await _repository.beginRun(
        runId: runId,
        novelId: novelId,
        mode: request.mode,
      );
      runBegan = true;

      // 300X-first: when the first post links a chapter directory that
      // spans other threads, stage those chapters directly. On any weak
      // evidence or failure the untouched author-floor crawl below runs.
      NovelChapterDirectoryPlan? directoryPlan;
      var directoryStaged = false;
      ThreadDetailData? preloadedDirectoryPage;
      String? directoryFailureSummary;
      String? directoryObservedAuthorId;
      if (_directoryPlanner != null && _externalChapterGateway != null) {
        final attempt = await _attemptExternalDirectory(
          novelId: novelId,
          tid: tid,
          publisherId: publisherId,
          runId: runId,
          mode: request.mode,
        );
        directoryPlan = attempt.plan;
        directoryFailureSummary = attempt.failureSummary;
        directoryObservedAuthorId = attempt.observedThreadAuthorId;
        developer.log(
          'Directory attempt finished: staged=${attempt.staged} '
          'accepted=${attempt.acceptedCount} '
          'hasExternalDirectory=${attempt.plan?.hasExternalDirectory ?? false} '
          'failure=${attempt.failureSummary ?? 'none'} '
          'firstPageAuthorFiltered=${attempt.firstPageIsAuthorFiltered} '
          'mode=${request.mode.name} tid=$tid',
          name: 'NovelChapterSync',
        );
        CrashReporting.breadcrumb(
          'sync',
          'directory staged=${attempt.staged} accepted=${attempt.acceptedCount} '
              'failure=${attempt.failureSummary ?? 'none'}',
        );
        if (attempt.staged) {
          directoryStaged = true;
          acceptedCount = attempt.acceptedCount;
          lastSeenPid = attempt.lastSeenPid;
          sourceTitle = attempt.sourceTitle ?? sourceTitle;
          page = 1;
          fetchedPages = 1;
        } else {
          // The directory probe already fetched author page one through the
          // governed API; the crawl fallback reuses it instead of pulling
          // the same page twice. An HTML-channel probe page is unfiltered
          // and must never stand in for an author-filtered crawl page.
          if (attempt.firstPageIsAuthorFiltered) {
            preloadedDirectoryPage = attempt.firstPage;
          }
        }
      }
      if (!directoryStaged && directoryPlan?.hasExternalDirectory == true) {
        // A directory-driven novel whose directory refresh failed used to
        // fail the incremental run outright. The author-floor crawl is the
        // one path proven reliable (it is the entire pre-300X behavior), so
        // it runs as a last resort instead of being blocked: a true
        // multi-thread directory novel yields no crawl chapters and still
        // surfaces the classified zero-chapter error below (with the
        // directory failure digest), while a mis-detected single-thread
        // novel gets rescued by the crawl instead of "nothing scanned".
        developer.log(
          'Directory plan present but not staged; falling through to the '
          'author-floor crawl (mode=${request.mode.name}).',
          name: 'NovelChapterSync',
        );
      }

      // The author-filtered crawl is the fast path for ordinary threads, but
      // it is not fatal: a permission stub, an empty page, or a pagination
      // guard must not kill the run, because the mobile-HTML full scan below
      // reads the very same thread through the unfiltered viewthread.
      try {
        while (!directoryStaged) {
          if (page > maxAuthorPages) {
            throw NovelChapterSyncException(
              NovelChapterSyncFailureCode.synchronizationFailed,
              detail:
                  'Author-filtered crawl exceeded the defensive page limit '
                  '($maxAuthorPages).',
            );
          }
          _emit(
            NovelChapterSyncProgress(
              runId: runId,
              novelId: novelId,
              mode: request.mode,
              phase: NovelChapterSyncPhase.fetchingPage,
              currentPage: page,
              totalPages: totalPages,
              acceptedCount: acceptedCount,
            ),
          );
          ThreadDetailData detail;
          if (preloadedDirectoryPage != null &&
              page == 1 &&
              fetchedPages == 0) {
            detail = preloadedDirectoryPage;
            preloadedDirectoryPage = null;
          } else {
            detail = await _governor.schedule(
              () => _threadGateway.loadAuthorPostsPage(
                tid: tid,
                authorId: publisherId,
                page: page,
                postsPerPage: 200,
              ),
            );
          }
          fetchedPages++;
          CrashReporting.breadcrumb(
            'sync',
            'crawl page=$page posts=${detail.posts.length} '
                'hasMore=${detail.hasMore} totalPages=$totalPages accepted=$acceptedCount',
          );
          if (detail.tid.trim().isNotEmpty && detail.tid.trim() != tid) {
            throw const NovelChapterSyncException(
              NovelChapterSyncFailureCode.synchronizationFailed,
              detail:
                  'Author-filtered response tid does not match its request.',
            );
          }
          if (detail.currentPage > 0 && detail.currentPage != page) {
            throw NovelChapterSyncException(
              NovelChapterSyncFailureCode.synchronizationFailed,
              detail:
                  'Author-filtered response page ${detail.currentPage} does not '
                  'match requested page $page.',
            );
          }
          totalPages = _estimatedTotalPages(detail);
          if (detail.posts.isEmpty && detail.hasMore) {
            throw NovelChapterSyncException(
              NovelChapterSyncFailureCode.synchronizationFailed,
              detail:
                  'Author-filtered page $page is empty before the last page.',
            );
          }
          if (fetchedPages == 1) {
            final sanitizedTitle = _titleSanitizer.sanitize(detail.subject);
            sourceTitle = sanitizedTitle.isEmpty ? null : sanitizedTitle;
          }

          _emit(
            NovelChapterSyncProgress(
              runId: runId,
              novelId: novelId,
              mode: request.mode,
              phase: NovelChapterSyncPhase.parsingPage,
              currentPage: page,
              totalPages: totalPages,
              acceptedCount: acceptedCount,
            ),
          );
          // 按作者名把本页楼层分组。作者过滤兜底：远端若没按作者筛选，会把整页
          // 读者回复都当章节切（目录污染 + 章节数爆炸的主因之一），这里只保留
          // 楼主（publisherId 或原帖作者名）的楼层。
          final String opAuthorName = detail.author.trim();
          var pagePosts = detail.posts;
          if (opAuthorName.isNotEmpty || publisherId.isNotEmpty) {
            final filtered = pagePosts
                .where((post) {
                  final postAuthorId = post.authorId.trim();
                  final postAuthorName = post.author.trim();
                  return (publisherId.isNotEmpty &&
                          postAuthorId == publisherId) ||
                      (opAuthorName.isNotEmpty &&
                          postAuthorName == opAuthorName) ||
                      // 多译者/合作账号发布的章节楼：有明确章节标题且正文
                      // 足够长，放宽作者过滤以免整段目录丢失。
                      X300NovelEpisodeComposer.looksLikeStrongChapterPost(
                        post,
                      );
                })
                .toList(growable: false);
            if (filtered.isNotEmpty) {
              pagePosts = filtered;
            } else {
              // 网关按 uid 匹配到作者但显示名与帖子作者不一致时，若本页只有
              // 单一作者则信任它；多作者混杂则宁可丢弃，也不污染目录。
              final Set<String> authors = pagePosts
                  .map((post) => post.author.trim())
                  .where((name) => name.isNotEmpty)
                  .toSet();
              if (authors.length > 1) {
                pagePosts = const <ThreadPost>[];
              }
            }
          }
          final bool groupComposesWholeSet =
              _episodeComposer is X300NovelEpisodeComposer;
          final candidateAuthors = pagePosts
              .where(
                (post) =>
                    post.pid.trim().isNotEmpty &&
                    !seenPids.contains(post.pid.trim()),
              )
              .map((post) => post.author.trim())
              .toSet();
          // 同一页混有多个译者账号的章节楼时，按楼层原顺序整组交给一次
          // 切章，避免按作者分组把目录顺序打乱。
          final bool mergeAcrossAuthors =
              groupComposesWholeSet && candidateAuthors.length > 1;
          final groupsByAuthor = <String, List<ThreadPost>>{};
          for (final post in pagePosts) {
            final pid = post.pid.trim();
            if (pid.isEmpty || seenPids.contains(pid)) {
              continue;
            }
            final groupKey = mergeAcrossAuthors
                ? '__thread_page__'
                : post.author.trim();
            groupsByAuthor
                .putIfAbsent(groupKey, () => <ThreadPost>[])
                .add(post);
          }
          final drafts = <NovelEpisodeDraft>[];
          for (final group in groupsByAuthor.values) {
            if (!groupComposesWholeSet) {
              // 测试替身/自定义 composer 只按锚点楼切章：保留逐楼调用语义。
              for (final post in group) {
                final pid = post.pid.trim();
                if (pid.isEmpty || seenPids.contains(pid)) {
                  continue;
                }
                final composed = (await _composeBatch(<_ComposeBatchItem>[
                  _ComposeBatchItem(
                    novelId: novelId,
                    tid: tid,
                    publisherId: publisherId,
                    post: post,
                    sameAuthorContinuations: group,
                    authorFilteredPage: page,
                  ),
                ])).first;
                if (composed.isEmpty) {
                  continue;
                }
                var draftOrder = acceptedCount;
                for (final draft in composed) {
                  final sourcePid = draft.sourcePid.trim();
                  if (sourcePid.isNotEmpty) seenPids.add(sourcePid);
                  final directoryTitle = directoryPlan
                      ?.titlesByPid[sourcePid]
                      ?.trim();
                  final reordered = _withOrderIndex(draft, draftOrder++);
                  drafts.add(
                    directoryTitle == null || directoryTitle.isEmpty
                        ? reordered
                        : _withEpisodeTitle(reordered, directoryTitle),
                  );
                }
                seenPids.add(pid);
                acceptedCount += composed.length;
                lastSeenPid = pid;
              }
              continue;
            }
            final anchor = group.first;
            // 300X resolves chapters against the whole author-floor group, not
            // a single post. 同一作者组只切一次：组内每篇楼当作锚点都会得到
            // 同一组帖子，重复切章既慢又会重复产出同一批章节。
            final composed = (await _composeBatch(<_ComposeBatchItem>[
              _ComposeBatchItem(
                novelId: novelId,
                tid: tid,
                publisherId: publisherId,
                post: anchor,
                sameAuthorContinuations: group,
                authorFilteredPage: page,
              ),
            ])).first;
            // 无论是否切出章节，本组楼层都已处理过，不要换锚点重试。
            for (final post in group) {
              final pid = post.pid.trim();
              if (pid.isNotEmpty) seenPids.add(pid);
            }
            if (composed.isEmpty) {
              continue;
            }
            var draftOrder = acceptedCount;
            for (final draft in composed) {
              final sourcePid = draft.sourcePid.trim();
              if (sourcePid.isNotEmpty) seenPids.add(sourcePid);
              // 用章节自己源楼的目录标题（300X 内嵌目录）覆盖，按章节 sourcePid
              // 查表；用锚点楼的标题会把整组章节刷成同一个名字。
              final directoryTitle = directoryPlan?.titlesByPid[sourcePid]?.trim();
              final reordered = _withOrderIndex(draft, draftOrder++);
              drafts.add(
                directoryTitle == null || directoryTitle.isEmpty
                    ? reordered
                    : _withEpisodeTitle(reordered, directoryTitle),
              );
            }
            acceptedCount += composed.length;
            lastSeenPid = anchor.pid.trim();
          }
          if (drafts.isNotEmpty) {
            CrashReporting.breadcrumb(
              'sync',
              'stage page=$page drafts=${drafts.length} accepted=$acceptedCount',
            );
            await _stageChunked(
              runId: runId,
              episodes: drafts,
              seenEpisodeIds: stagedEpisodeIds,
            );
          }
          if (!detail.hasMore) {
            break;
          }
          page++;
        }
      } catch (crawlError) {
        // A crawl failure must never silently promote the pages staged so
        // far: the error propagates to the run-level handler, which drops
        // this run's staging and surfaces the failure. The mobile-HTML full
        // scan below stays the recovery for a crawl that COMPLETES but
        // yields nothing (permission-shell threads), not for one that broke.
        rethrow;
      }

      // 300X inline-directory supplement: floors the first post vouches for
      // by pid but the author-filtered crawl never saw (permission stubs,
      // renamed or co-authoring accounts) are still chapters. The anchor
      // redirect fetches exactly those floors instead of guessing.
      if (!directoryStaged &&
          request.mode != NovelChapterSyncMode.incremental &&
          _externalChapterGateway != null &&
          directoryPlan != null &&
          directoryPlan.titlesByPid.isNotEmpty) {
        final missingTitles = directoryPlan.titlesByPid.entries
            .where((entry) => !seenPids.contains(entry.key.trim()))
            .toList();
        for (final entry in missingTitles) {
          final pid = entry.key.trim();
          if (pid.isEmpty) {
            continue;
          }
          NovelExternalChapterLoad? load;
          try {
            load = await _externalChapterGateway.loadChapterThreadByPost(
              tid: tid,
              pid: pid,
            );
          } catch (error) {
            developer.log(
              'Novel inline-directory supplement failed',
              name: 'NovelChapterSync',
              error: error,
            );
          }
          if (load == null) {
            continue;
          }
          // Duplicate-目录 guard: the author crawl may have staged this
          // chapter's body floors while missing the directory anchor (a pure
          // title shell composes empty and never enters seenPids). Re-staging
          // the anchor would emit the same chapter twice — one with body, one
          // an empty shell. When any continuation floor of this chapter is
          // already staged, the body is covered; skip the supplement.
          final chapterAlreadyStaged = load.sameAuthorContinuations.any(
            (post) => seenPids.contains(post.pid.trim()),
          );
          if (chapterAlreadyStaged) {
            continue;
          }
          final chapterPublisherId = load.firstPost.authorId.trim().isEmpty
              ? publisherId
              : load.firstPost.authorId.trim();
          final composed = (await _composeBatch(<_ComposeBatchItem>[
            _ComposeBatchItem(
              novelId: novelId,
              tid: tid,
              publisherId: chapterPublisherId,
              post: load.firstPost,
              sameAuthorContinuations: load.sameAuthorContinuations,
              titleOverride: entry.value,
              firstPostIsChapter: true,
              authorFilteredPage: 1,
            ),
          ])).first;
          if (composed.isEmpty) {
            continue;
          }
          final reordered = <NovelEpisodeDraft>[
            for (var i = 0; i < composed.length; i++)
              _withOrderIndex(composed[i], acceptedCount + i),
          ];
          await _stageChunked(
            runId: runId,
            episodes: reordered,
            seenEpisodeIds: stagedEpisodeIds,
          );
          seenPids.add(pid);
          acceptedCount += reordered.length;
          lastSeenPid = pid;
        }
      }

      // 300X `_loadFullThread` fallback: when the author-filtered crawl and
      // the inline supplement together yielded nothing, walk the thread's
      // unfiltered mobile viewthread pages and collect the original poster's
      // floors. This is the channel that still works for permission-shell
      // threads where the author-filtered API answers with a stub.
      if (!directoryStaged && acceptedCount == 0) {
        final scanned = await _scanThreadViaMobileHtml(
          novelId: novelId,
          tid: tid,
          publisherId: publisherId,
          runId: runId,
          observedAuthorId: directoryObservedAuthorId,
          seenPids: seenPids,
          orderIndexStart: acceptedCount,
        );
        if (scanned > 0) {
          acceptedCount += scanned;
          if (fetchedPages == 0) {
            fetchedPages = 1;
          }
        }
      }

      if (acceptedCount == 0) {
        // Classify the terminal zero-chapter failure: the hydration
        // controller stores the code and the resolver renders it, so a
        // thread that yields no readable chapters surfaces a visible error
        // instead of an endless spinner. The observed-author hint names a
        // publisher/author mismatch (e.g. a stale favorite record) as the
        // concrete reason the author-filtered crawl could never match.
        final observedAuthor = directoryObservedAuthorId?.trim() ?? '';
        final mismatchHint =
            observedAuthor.isNotEmpty && observedAuthor != publisherId
            ? ' Thread author ($observedAuthor) does not match the saved '
                  'publisher ($publisherId); the author-filtered crawl can '
                  'never match this thread.'
            : '';
        throw NovelChapterSyncException(
          NovelChapterSyncFailureCode.synchronizationFailed,
          detail:
              'No valid publisher chapters were found.'
              '${directoryFailureSummary ?? ''}'
              '$mismatchHint',
        );
      }
      final checkpoint = NovelChapterSyncCheckpoint(
        novelId: novelId,
        publisherId: publisherId,
        lastCompletedAuthorPage: page,
        lastSeenPid: lastSeenPid,
        completedAt: _clock(),
      );
      _emit(
        NovelChapterSyncProgress(
          runId: runId,
          novelId: novelId,
          mode: request.mode,
          phase: NovelChapterSyncPhase.committing,
          currentPage: page,
          totalPages: totalPages,
          acceptedCount: acceptedCount,
        ),
      );
      CrashReporting.breadcrumb(
        'sync',
        'promote begin accepted=$acceptedCount page=$page totalPages=$totalPages',
      );
      final result = await _repository.promote(
        runId: runId,
        request: request,
        checkpoint: checkpoint,
        fetchedPages: fetchedPages,
        sourceTitle: sourceTitle,
      );
      _emit(
        NovelChapterSyncProgress(
          runId: runId,
          novelId: novelId,
          mode: request.mode,
          phase: NovelChapterSyncPhase.completed,
          currentPage: page,
          totalPages: totalPages,
          acceptedCount: acceptedCount,
        ),
      );
      CrashReporting.breadcrumb(
        'sync',
        'promote done inserted=${result.insertedCount} updated=${result.updatedCount} '
            'total=${result.totalCount}',
      );
      _shelfRefreshBus?.notify(
        modules: const <LibraryModuleKey>{LibraryModuleKey.novel},
        reason: switch (request.mode) {
          NovelChapterSyncMode.initialFull =>
            'novel_initial_chapter_hydration_completed',
          NovelChapterSyncMode.incremental =>
            'novel_incremental_chapter_sync_completed',
          NovelChapterSyncMode.fullRefresh =>
            'novel_full_chapter_refresh_completed',
        },
        source: LibraryMutationSource.novelRefresh,
        workId: novelId,
        tid: tid,
        payload: <String, Object?>{
          'insertedCount': result.insertedCount,
          'updatedCount': result.updatedCount,
          'totalCount': result.totalCount,
        },
      );
      return result;
    } catch (error, stackTrace) {
      CrashReporting.breadcrumb('sync', 'failed novel=$novelId error=$error');
      try {
        await _repository.discardRun(runId);
      } catch (_) {
        // Preserve the synchronization error; stale staging is removed by the
        // next beginRun for this novel.
      }
      if (runBegan) {
        try {
          final failureCode = _failureCode(error);
          await _sourceStateRepository.setHydrationState(
            novelId: novelId,
            state: request.mode == NovelChapterSyncMode.initialFull
                ? NovelChapterHydrationState.failed
                : NovelChapterHydrationState.ready,
            lastError: failureCode.storageValue,
          );
        } catch (_) {
          // A missing source row is already represented by the original error.
        }
      }
      _emit(
        NovelChapterSyncProgress(
          runId: runId,
          novelId: novelId,
          mode: request.mode,
          phase: NovelChapterSyncPhase.failed,
          currentPage: page,
          totalPages: totalPages,
          acceptedCount: acceptedCount,
          failureCode: _failureCode(error),
          diagnosticDetail: error is NovelChapterSyncException
              ? error.detail
              : error,
        ),
      );
      developer.log(
        'Novel chapter synchronization failed',
        name: 'NovelChapterSync',
        error: error,
        stackTrace: stackTrace,
      );
      Error.throwWithStackTrace(error, stackTrace);
    }
  }

  /// Stages chapters from a cross-thread chapter directory found in the
  /// first post. Returns staged=false (leaving staging clean) whenever the
  /// evidence is weak, a fetch fails broadly, or fewer than two chapters
  /// could be composed, so the author-floor crawl remains the fallback.
  Future<_DirectoryAttempt> _attemptExternalDirectory({
    required String novelId,
    required String tid,
    required String publisherId,
    required String runId,
    required NovelChapterSyncMode mode,
  }) async {
    // The plan itself is evidence and survives fetch failures: an
    // incremental run must still know the novel is directory-driven.
    NovelChapterDirectoryPlan? planned;
    try {
      // 300X discovery: the plain mobile viewthread first post is readable
      // whenever the thread is — including readperm-restricted threads where
      // the author-filtered API answers with a permission stub instead of
      // posts. The governed API probe stays as the fallback when the plain
      // page fails or carries no posts.
      ThreadDetailData? detail;
      var firstPageIsAuthorFiltered = false;
      try {
        // Fast-fail the mobile HTML channel: on timeout or transport error
        // the governed author-API probe below takes over, so a slow or
        // WAF-challenged viewthread never drags the whole run.
        detail = await _externalChapterGateway!
            .loadThreadFirstPage(tid: tid)
            .timeout(_htmlFirstPageTimeout);
        developer.log(
          'Mobile HTML first-page discovery succeeded for tid=$tid '
          '(posts=${detail.posts.length}).',
          name: 'NovelChapterSync',
        );
      } catch (error) {
        developer.log(
          'Novel HTML first-page discovery failed; probing the author API '
          '(tid=$tid)',
          name: 'NovelChapterSync',
          error: error,
        );
      }
      ThreadPost? firstPost;
      final plainPage = detail;
      if (plainPage != null) {
        for (final post in plainPage.posts) {
          if (post.isFirst || post.number == 1) {
            firstPost = post;
            break;
          }
        }
        firstPost ??= plainPage.posts.isEmpty ? null : plainPage.posts.first;
      }
      if (firstPost == null) {
        final apiPage = await _governor.schedule(
          () => _threadGateway.loadAuthorPostsPage(
            tid: tid,
            authorId: publisherId,
            page: 1,
            postsPerPage: 200,
          ),
        );
        detail = apiPage;
        firstPageIsAuthorFiltered = true;
        for (final post in apiPage.posts) {
          if (post.isFirst || post.number == 1) {
            firstPost = post;
            break;
          }
        }
      }
      if (firstPost == null) {
        return _DirectoryAttempt(
          firstPage: detail,
          firstPageIsAuthorFiltered: firstPageIsAuthorFiltered,
        );
      }
      // firstPost was found on [detail], so it is non-null from here on;
      // the explicit capture keeps the downstream reads promotion-free.
      final pageDetail = detail!;
      // The plain HTML first post names the thread's actual author. When it
      // disagrees with the stored publisher id, the author-filtered crawl can
      // only ever return an empty page; carry the observation so the
      // zero-chapter error can name the mismatch instead of failing silently.
      final trimmedObservedAuthor = firstPost.authorId.trim();
      final observedThreadAuthorId =
          firstPageIsAuthorFiltered || trimmedObservedAuthor.isEmpty
          ? null
          : trimmedObservedAuthor;
      final plan = _directoryPlanner!.plan(
        tid: tid,
        firstPostHtml: firstPost.message,
      );
      planned = plan;
      final sanitizedTitle = _titleSanitizer.sanitize(pageDetail.subject);
      final sourceTitle = sanitizedTitle.isEmpty ? null : sanitizedTitle;
      if (!plan.hasExternalDirectory) {
        return _DirectoryAttempt(
          plan: plan,
          sourceTitle: sourceTitle,
          firstPage: pageDetail,
          firstPageIsAuthorFiltered: firstPageIsAuthorFiltered,
          observedThreadAuthorId: observedThreadAuthorId,
        );
      }

      // 300X priority: an explicit tag directory page outranks inline links,
      // so tag topics come first and inline links only add what they miss.
      final references = <NovelChapterReference>[];
      final seenReferenceTids = <String>{tid};
      for (final tagReference in plan.tagReferences) {
        try {
          // Tag directories are one or two requests; they bypass the legacy
          // governor like the rest of the 300X primary chain.
          final topics = await _externalChapterGateway!.loadTagDirectoryTopics(
            tagId: tagReference.tagId,
          );
          for (final topic in topics) {
            final topicTid = topic.tid.trim();
            if (topicTid.isEmpty || !seenReferenceTids.add(topicTid)) {
              continue;
            }
            references.add(
              NovelChapterReference(
                kind: NovelChapterReferenceKind.externalThread,
                title: topic.title,
                tid: topicTid,
              ),
            );
          }
        } catch (error) {
          // A broken tag directory degrades to the inline references below.
          developer.log(
            'Novel tag directory expansion failed',
            name: 'NovelChapterSync',
            error: error,
          );
        }
      }
      for (final reference in plan.externalReferences) {
        final referenceTid = reference.tid;
        if (referenceTid == null || !seenReferenceTids.add(referenceTid)) {
          continue;
        }
        references.add(reference);
      }

      var acceptedCount = 0;
      String? lastSeenPid;
      final failureTally = <String, int>{};
      // The directory references load through a small staggered pool: no
      // 700ms governor wait per chapter (300X proves the server tolerates
      // unpaced requests), but never a full burst either.
      final poolSize = primaryChapterPoolSize < 1 ? 1 : primaryChapterPoolSize;
      for (var start = 0; start < references.length; start += poolSize) {
        final stop = start + poolSize < references.length
            ? start + poolSize
            : references.length;
        final loaded = await Future.wait(
          references.sublist(start, stop).map(_loadChapterReference),
        );
        final pending = <_ComposeBatchItem>[];
        for (final (reference, load, failureReason) in loaded) {
          if (load == null) {
            final key = failureReason ?? 'empty_result';
            failureTally[key] = (failureTally[key] ?? 0) + 1;
            continue;
          }
          final chapterTid = reference.tid;
          if (chapterTid == null) {
            continue;
          }
          final chapterPost = load.firstPost;
          // The directory itself vouches for the chapter thread, so its
          // first-post author is the effective publisher for eligibility
          // (300X trusts the linked directory over the source publisher id).
          final chapterPublisherId = chapterPost.authorId.trim().isEmpty
              ? publisherId
              : chapterPost.authorId.trim();
          pending.add(
            _ComposeBatchItem(
              novelId: novelId,
              tid: chapterTid,
              publisherId: chapterPublisherId,
              post: chapterPost,
              sameAuthorContinuations: load.sameAuthorContinuations,
              titleOverride: reference.title,
              firstPostIsChapter: true,
              authorFilteredPage: 1,
            ),
          );
        }
        // 整批章节的 HTML 解析/切章放到后台 isolate 执行，主 isolate 只做
        // 轻量的落库调度；旧实现在主线程逐章 compose，目录越长卡顿时间越久。
        final composedBatch = await _composeBatch(pending);
        final batchDrafts = <NovelEpisodeDraft>[];
        for (var i = 0; i < composedBatch.length; i++) {
          final composed = composedBatch[i];
          if (composed.isEmpty) {
            continue;
          }
          for (final draft in composed) {
            batchDrafts.add(_withOrderIndex(draft, acceptedCount++));
          }
          lastSeenPid = pending[i].post.pid.trim();
        }
        if (batchDrafts.isNotEmpty) {
          // 分批落库，避免单次平台通道消息过大触发 Java 层 OOM。
          await _stageChunked(runId: runId, episodes: batchDrafts);
        }
        // 目录主链的进度按「已处理章节引用数 / 总引用数」推进（每批一次），
        // 避免进度条停在 1/1 造成「转圈无进度」的观感。
        _emit(
          NovelChapterSyncProgress(
            runId: runId,
            novelId: novelId,
            mode: mode,
            phase: NovelChapterSyncPhase.parsingPage,
            currentPage: stop,
            totalPages: references.length,
            acceptedCount: acceptedCount,
          ),
        );
        if (stop < references.length) {
          await _primaryDelay(primaryChapterStagger);
        }
      }

      final failureSummary = failureTally.isEmpty
          ? null
          : _formatFailureSummary(
              referenceCount: references.length,
              failureTally: failureTally,
            );
      if (acceptedCount >= 2) {
        return _DirectoryAttempt(
          plan: plan,
          staged: true,
          acceptedCount: acceptedCount,
          lastSeenPid: lastSeenPid,
          sourceTitle: sourceTitle,
          firstPage: pageDetail,
          firstPageIsAuthorFiltered: firstPageIsAuthorFiltered,
          failureSummary: failureSummary,
          observedThreadAuthorId: observedThreadAuthorId,
        );
      }
      // Weak result: wipe this attempt's staging so the author-floor crawl
      // starts from a clean run.
      if (acceptedCount > 0) {
        await _repository.discardRun(runId);
        await _repository.beginRun(runId: runId, novelId: novelId, mode: mode);
      }
      return _DirectoryAttempt(
        plan: plan,
        sourceTitle: sourceTitle,
        firstPage: pageDetail,
        firstPageIsAuthorFiltered: firstPageIsAuthorFiltered,
        failureSummary: failureSummary,
        observedThreadAuthorId: observedThreadAuthorId,
      );
    } catch (_) {
      // Any directory-mode problem degrades to the previous behavior.
      try {
        await _repository.discardRun(runId);
      } catch (_) {
        // beginRun below re-initializes staging.
      }
      return _DirectoryAttempt(plan: planned);
    }
  }

  /// 300X's `_loadFullThread`: walks the thread's unfiltered mobile viewthread
  /// pages and collects the original poster's floors as chapters.
  ///
  /// This is the reliable channel when the author-filtered API answers with a
  /// permission stub or empty pages — the plain viewthread renders whenever
  /// the thread itself is readable. Page-level failures are skipped (three
  /// consecutive failures abort the scan) so a partially readable thread
  /// still yields whatever chapters it can. Never throws.
  Future<int> _scanThreadViaMobileHtml({
    required String novelId,
    required String tid,
    required String publisherId,
    required String runId,
    required String? observedAuthorId,
    required Set<String> seenPids,
    required int orderIndexStart,
  }) async {
    final gateway = _externalChapterGateway;
    if (gateway == null) {
      return 0;
    }
    // 300X collects the original poster's floors. The first post's author, as
    // observed on the plain HTML channel, is the authoritative poster; the
    // saved publisher id is the fallback when the observation is absent.
    final observed = observedAuthorId?.trim() ?? '';
    final effectiveAuthor = observed.isNotEmpty ? observed : publisherId.trim();
    var staged = 0;
    var consecutiveFailures = 0;
    var page = 1;
    // OP's author name captured from the thread's opening floor, used as the
    // name-based fallback when a floor's uid fails to parse (300X matches by
    // name, never by uid).
    var opAuthorName = '';
    while (page <= maxAuthorPages) {
      final ThreadDetailData detail;
      try {
        detail = await gateway.loadThreadPage(tid: tid, page: page);
        consecutiveFailures = 0;
      } catch (error) {
        consecutiveFailures++;
        developer.log(
          'Mobile-HTML full-scan page $page failed for tid=$tid '
          '(consecutive=$consecutiveFailures)',
          name: 'NovelChapterSync',
          error: error,
        );
        if (consecutiveFailures >= 3) {
          break;
        }
        page++;
        await _primaryDelay(primaryChapterStagger);
        continue;
      }
      // Stage per page instead of accumulating the whole thread's drafts in
      // memory: the old end-loaded batch risked an OOM crash on very long
      // threads. One page at a time keeps the peak bounded.
      final pending = <_ComposeBatchItem>[];
      final pendingPids = <String>[];
      for (final post in detail.posts) {
        // 300X's _loadFullThread collects the OP's floors by author *name*.
        // A uid-only filter here dropped floors whose uid link failed to
        // parse, so chapters 300X still listed came back empty in yuri300. The
        // thread's opening floor is the OP; capture its name and fall back
        // to it when the uid is missing, matching 300X.
        if (opAuthorName.isEmpty && (post.isFirst || post.number == 1)) {
          opAuthorName = post.author.trim();
        }
        final pid = post.pid.trim();
        if (pid.isEmpty || seenPids.contains(pid)) {
          continue;
        }
        // Only the original poster's floors are chapters; other members'
        // replies are skipped.
        final authorId = post.authorId.trim();
        final postAuthorName = post.author.trim();
        final matchesUid =
            effectiveAuthor.isNotEmpty && authorId == effectiveAuthor;
        final matchesName =
            opAuthorName.isNotEmpty && postAuthorName == opAuthorName;
        if (!matchesUid && !matchesName) {
          continue;
        }
        pending.add(
          _ComposeBatchItem(
            novelId: novelId,
            tid: tid,
            publisherId: publisherId,
            post: post,
            authorFilteredPage: page,
          ),
        );
        pendingPids.add(pid);
      }
      final drafts = <NovelEpisodeDraft>[];
      final composedBatch = await _composeBatch(pending);
      for (var i = 0; i < composedBatch.length; i++) {
        final composed = composedBatch[i];
        if (composed.isEmpty) {
          continue;
        }
        for (final draft in composed) {
          drafts.add(_withOrderIndex(draft, orderIndexStart + staged++));
        }
        seenPids.add(pendingPids[i]);
      }
      if (drafts.isNotEmpty) {
        await _stageChunked(runId: runId, episodes: drafts);
      }
      if (!detail.hasMore) {
        break;
      }
      page++;
      await _primaryDelay(primaryChapterStagger);
    }
    if (staged > 0) {
      developer.log(
        'Mobile-HTML full-scan staged $staged chapters for tid=$tid',
        name: 'NovelChapterSync',
      );
    }
    return staged;
  }

  /// 把一批待切章帖子放到后台 isolate 里做 HTML 解析/切章（仅 300X 真实
  /// 解析器；测试注入的替身仍在当前 isolate 同步执行）。隔离区不可用时退回
  /// 当前 isolate，保证功能不受影响。
  Future<List<List<NovelEpisodeDraft>>> _composeBatch(
    List<_ComposeBatchItem> items,
  ) async {
    if (items.isEmpty) {
      return const <List<NovelEpisodeDraft>>[];
    }
    final composer = _episodeComposer;
    if (composer is X300NovelEpisodeComposer) {
      try {
        return await _composeWorker.compose(items);
      } catch (_) {
        // 常驻 worker 异常时重启，再失败才退回主 isolate。
        _composeWorker.reset();
        try {
          return await _composeWorker.compose(items);
        } catch (_) {
          // fall through to the main-isolate path
        }
      }
    }
    return <List<NovelEpisodeDraft>>[
      for (final item in items)
        composer.compose(
          novelId: item.novelId,
          tid: item.tid,
          publisherId: item.publisherId,
          post: item.post,
          sameAuthorContinuations: item.sameAuthorContinuations,
          titleOverride: item.titleOverride,
          firstPostIsChapter: item.firstPostIsChapter,
          authorFilteredPage: item.authorFilteredPage,
          orderIndexStart: 0,
        ),
    ];
  }

  /// 分批把章节草稿写入 staging。单章 rawHtml/plainText/paragraphs 会经由
  /// sqflite 平台通道序列化到 Java 堆；旧实现一次把整页/整次目录（曾达
  /// 8064 章）塞进一个消息，Android 侧 384MB 堆直接 OutOfMemory。这里同时
  /// 限制条数与字符预算，并按 episodeId 去重，保证任何规模都只发小消息。
  Future<void> _stageChunked({
    required String runId,
    required List<NovelEpisodeDraft> episodes,
    Set<String>? seenEpisodeIds,
  }) async {
    if (episodes.isEmpty) {
      return;
    }
    const int maxItems = 32;
    const int maxChars = 160 * 1024;
    var chunk = <NovelEpisodeDraft>[];
    var chunkChars = 0;

    Future<void> flush() async {
      if (chunk.isEmpty) {
        return;
      }
      await _repository.stageEpisodes(runId: runId, episodes: chunk);
      chunk = <NovelEpisodeDraft>[];
      chunkChars = 0;
    }

    for (final draft in episodes) {
      final episodeId = draft.episodeId.trim();
      if (seenEpisodeIds != null) {
        if (episodeId.isEmpty || !seenEpisodeIds.add(episodeId)) {
          continue;
        }
      }
      var size = draft.rawHtml.length + draft.plainText.length + 128;
      for (final paragraph in draft.paragraphs) {
        size += paragraph.length;
      }
      if (chunk.isNotEmpty &&
          (chunk.length >= maxItems || chunkChars + size > maxChars)) {
        await flush();
      }
      chunk.add(draft);
      chunkChars += size;
    }
    await flush();
  }

  NovelEpisodeDraft _withOrderIndex(NovelEpisodeDraft draft, int orderIndex) {
    return NovelEpisodeDraft(
      episodeId: draft.episodeId,
      novelId: draft.novelId,
      sourceTid: draft.sourceTid,
      sourcePid: draft.sourcePid,
      sourcePage: draft.sourcePage,
      episodeTitle: draft.episodeTitle,
      orderIndex: orderIndex,
      datelineText: draft.datelineText,
      rawHtml: draft.rawHtml,
      plainText: draft.plainText,
      paragraphs: draft.paragraphs,
      imageUrls: draft.imageUrls,
    );
  }

  NovelEpisodeDraft _withEpisodeTitle(NovelEpisodeDraft draft, String title) {
    return NovelEpisodeDraft(
      episodeId: draft.episodeId,
      novelId: draft.novelId,
      sourceTid: draft.sourceTid,
      sourcePid: draft.sourcePid,
      sourcePage: draft.sourcePage,
      episodeTitle: title,
      orderIndex: draft.orderIndex,
      datelineText: draft.datelineText,
      rawHtml: draft.rawHtml,
      plainText: draft.plainText,
      paragraphs: draft.paragraphs,
      imageUrls: draft.imageUrls,
    );
  }

  /// Loads one directory reference through the 300X primary chain: anchored
  /// references resolve through the single-request findpost redirect, the
  /// rest through the existing chapter-thread scan. Returns null (never
  /// throws) so one broken reference degrades only its own chapter. The
  /// third slot carries a compact failure reason used for the zero-chapter
  /// diagnostic digest.
  Future<(NovelChapterReference, NovelExternalChapterLoad?, String?)>
  _loadChapterReference(NovelChapterReference reference) async {
    final chapterTid = reference.tid;
    if (chapterTid == null) {
      return (reference, null, 'missing_tid');
    }
    final gateway = _externalChapterGateway!;
    try {
      final pid = reference.pid?.trim();
      if (pid != null && pid.isNotEmpty) {
        final anchored = await gateway.loadChapterThreadByPost(
          tid: chapterTid,
          pid: pid,
        );
        if (anchored != null) {
          return (reference, anchored, null);
        }
      }
      final load = await gateway.loadChapterThread(tid: chapterTid);
      return (reference, load, load == null ? 'empty_result' : null);
    } catch (error) {
      developer.log(
        'Novel chapter reference load failed',
        name: 'NovelChapterSync',
        error: error,
      );
      return (reference, null, _failureReason(error));
    }
  }

  /// Compact, user-safe reason for one chapter-load failure. Gateway errors
  /// carry the read-failure code (e.g. thread_detail_posts_missing), which
  /// separates a login wall from a parser mismatch or a transport block.
  static String _failureReason(Object error) {
    if (error is StateError) {
      final message = error.message.trim();
      if (message.isNotEmpty) {
        return message.length <= 40 ? message : message.substring(0, 40);
      }
    }
    return error.runtimeType.toString();
  }

  /// Digest of per-reference load failures for the zero-chapter error path,
  /// so the reader can tell why nothing parsed (login wall vs. parser
  /// mismatch vs. transport block) instead of a bare "no chapters".
  static String _formatFailureSummary({
    required int referenceCount,
    required Map<String, int> failureTally,
  }) {
    final sorted = failureTally.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    final parts = sorted
        .take(2)
        .map((entry) => '${entry.key} x${entry.value}')
        .join(', ');
    final extra = failureTally.length > 2
        ? ', +${failureTally.length - 2}'
        : '';
    final summary = ' Directory refs $referenceCount: $parts$extra.';
    return summary.length <= 110 ? summary : summary.substring(0, 110);
  }

  NovelChapterSyncCheckpoint? _validatedCheckpoint({
    required NovelChapterSyncRequest request,
    required String novelId,
    required String publisherId,
  }) {
    if (request.mode != NovelChapterSyncMode.incremental) {
      return request.checkpoint;
    }
    final checkpoint = request.checkpoint;
    if (checkpoint == null) {
      throw StateError(
        'Incremental novel synchronization requires a persisted checkpoint.',
      );
    }
    if (checkpoint.novelId.trim() != novelId ||
        checkpoint.publisherId.trim() != publisherId ||
        checkpoint.lastCompletedAuthorPage < 1) {
      throw StateError(
        'Incremental novel synchronization checkpoint does not match its '
        'request.',
      );
    }
    return checkpoint;
  }

  int _estimatedTotalPages(ThreadDetailData detail) {
    final perPage = detail.perPage <= 0 ? 200 : detail.perPage;
    final estimate = (detail.replies ~/ perPage) + 1;
    return estimate < detail.currentPage ? detail.currentPage : estimate;
  }

  void _removeInflight(String novelId, Future<NovelChapterSyncResult> run) {
    if (identical(_inflight[novelId], run)) {
      _inflight.remove(novelId);
    }
  }

  void _emit(NovelChapterSyncProgress progress) {
    _progressController(progress.novelId).add(progress);
  }

  StreamController<NovelChapterSyncProgress> _progressController(
    String novelId,
  ) {
    return _progressControllers.putIfAbsent(
      novelId,
      () => StreamController<NovelChapterSyncProgress>.broadcast(),
    );
  }

  void dispose() {
    for (final controller in _progressControllers.values) {
      controller.close();
    }
    _progressControllers.clear();
  }

  String _requireText(String value, String name) {
    final normalized = value.trim();
    if (normalized.isEmpty) {
      throw ArgumentError.value(value, name, 'must not be empty');
    }
    return normalized;
  }

  NovelChapterSyncFailureCode _failureCode(Object error) {
    return error is NovelChapterSyncException
        ? error.code
        : NovelChapterSyncFailureCode.synchronizationFailed;
  }

  static String _defaultRunId(String novelId, DateTime startedAt) {
    return '${startedAt.microsecondsSinceEpoch}:${novelId.hashCode}';
  }
}

class _DirectoryAttempt {
  _DirectoryAttempt({
    this.plan,
    this.staged = false,
    this.acceptedCount = 0,
    this.lastSeenPid,
    this.sourceTitle,
    this.firstPage,
    this.firstPageIsAuthorFiltered = false,
    this.failureSummary,
    this.observedThreadAuthorId,
  });

  final NovelChapterDirectoryPlan? plan;
  final bool staged;
  final int acceptedCount;
  final String? lastSeenPid;
  final String? sourceTitle;

  /// Author page one fetched while probing the directory. The crawl fallback
  /// reuses it so the same page is never pulled twice in one run.
  final ThreadDetailData? firstPage;

  /// True when [firstPage] came from the author-filtered API and may stand
  /// in for crawl page one. The HTML discovery channel returns an unfiltered
  /// page that must never be composed as author-filtered evidence.
  final bool firstPageIsAuthorFiltered;

  /// Compact digest of directory-reference load failures (top reasons with
  /// counts). Surfaced only through the zero-chapter / refresh-failure error
  /// path so a silent parse failure becomes diagnosable.
  final String? failureSummary;

  /// Author id of the thread's first post as observed on the plain HTML
  /// channel; null when discovery went through the author-filtered API (the
  /// id trivially equals the stored publisher then). Used only to enrich the
  /// zero-chapter error with a publisher/author mismatch hint.
  final String? observedThreadAuthorId;
}

/// 一批待切章帖子：只含纯数据（String / List<ThreadPost>），可安全跨 isolate。
class _ComposeBatchItem {
  const _ComposeBatchItem({
    required this.novelId,
    required this.tid,
    required this.publisherId,
    required this.post,
    this.sameAuthorContinuations = const <ThreadPost>[],
    this.titleOverride,
    this.firstPostIsChapter = false,
    required this.authorFilteredPage,
  });

  final String novelId;
  final String tid;
  final String publisherId;
  final ThreadPost post;
  final List<ThreadPost> sameAuthorContinuations;
  final String? titleOverride;
  final bool firstPostIsChapter;
  final int authorFilteredPage;
}

/// 顶层函数：在后台 isolate 中批量执行 300X 章节切分，避免长目录同步时
/// 在主 isolate 连续做重 HTML/正则解析把 UI 卡死。
List<List<NovelEpisodeDraft>> composeNovelBatchInIsolate(
  List<_ComposeBatchItem> items,
) {
  const composer = X300NovelEpisodeComposer();
  return <List<NovelEpisodeDraft>>[
    for (final item in items)
      composer.compose(
        novelId: item.novelId,
        tid: item.tid,
        publisherId: item.publisherId,
        post: item.post,
        sameAuthorContinuations: item.sameAuthorContinuations,
        titleOverride: item.titleOverride,
        firstPostIsChapter: item.firstPostIsChapter,
        authorFilteredPage: item.authorFilteredPage,
        orderIndexStart: 0,
      ),
  ];
}

/// 常驻后台切章 worker：整次同步只 spawn 一次 isolate，之后按消息往返，
/// 避免旧实现「每批章节 Isolate.run 新建一个 isolate」的固定开销和
/// 频繁线程创建导致的卡顿/内存抖动。
class _ComposeWorker {
  Isolate? _isolate;
  ReceivePort? _receivePort;
  SendPort? _sendPort;
  Future<void>? _ready;
  final Map<int, Completer<List<List<NovelEpisodeDraft>>>> _pending =
      <int, Completer<List<List<NovelEpisodeDraft>>>>{};
  int _nextId = 0;

  Future<void> _start() async {
    final receive = ReceivePort();
    final ready = Completer<SendPort>();
    receive.listen((Object? message) {
      if (message is SendPort) {
        if (!ready.isCompleted) ready.complete(message);
        return;
      }
      if (message == null) {
        // isolate 已退出：让所有等待者失败，由调用方重置并回退。
        if (!ready.isCompleted) {
          ready.completeError(StateError('compose worker exited'));
        }
        for (final completer in _pending.values) {
          if (!completer.isCompleted) {
            completer.completeError(StateError('compose worker exited'));
          }
        }
        _pending.clear();
        return;
      }
      final list = message as List<Object?>;
      final id = list[0]! as int;
      final completer = _pending.remove(id);
      if (completer == null || completer.isCompleted) return;
      if (list.length > 2) {
        completer.completeError(StateError('compose worker: ${list[2]}'));
      } else {
        completer.complete(list[1]! as List<List<NovelEpisodeDraft>>);
      }
    });
    final isolate = await Isolate.spawn<SendPort>(
      composeNovelWorkerEntry,
      receive.sendPort,
      errorsAreFatal: false,
      onExit: receive.sendPort,
    );
    _isolate = isolate;
    _receivePort = receive;
    _sendPort = await ready.future;
  }

  Future<List<List<NovelEpisodeDraft>>> compose(
    List<_ComposeBatchItem> items,
  ) async {
    _ready ??= _start();
    await _ready;
    final id = _nextId++;
    final completer = Completer<List<List<NovelEpisodeDraft>>>();
    _pending[id] = completer;
    _sendPort!.send(<Object?>[id, items]);
    return completer.future;
  }

  void reset() {
    for (final completer in _pending.values) {
      if (!completer.isCompleted) {
        completer.completeError(StateError('compose worker reset'));
      }
    }
    _pending.clear();
    _isolate?.kill(priority: Isolate.immediate);
    _isolate = null;
    _receivePort?.close();
    _receivePort = null;
    _sendPort = null;
    _ready = null;
  }
}

/// 常驻 worker 的 isolate 入口：循环接收 [id, items] 并回传切章结果。
void composeNovelWorkerEntry(SendPort replyPort) {
  final port = ReceivePort();
  replyPort.send(port.sendPort);
  const composer = X300NovelEpisodeComposer();
  port.listen((Object? message) {
    final list = message! as List<Object?>;
    final id = list[0]! as int;
    final items = list[1]! as List<_ComposeBatchItem>;
    try {
      final result = <List<NovelEpisodeDraft>>[
        for (final item in items)
          composer.compose(
            novelId: item.novelId,
            tid: item.tid,
            publisherId: item.publisherId,
            post: item.post,
            sameAuthorContinuations: item.sameAuthorContinuations,
            titleOverride: item.titleOverride,
            firstPostIsChapter: item.firstPostIsChapter,
            authorFilteredPage: item.authorFilteredPage,
            orderIndexStart: 0,
          ),
      ];
      replyPort.send(<Object?>[id, result]);
    } catch (error) {
      replyPort.send(<Object?>[id, null, error.toString()]);
    }
  });
}
