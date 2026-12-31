import 'package:content_title_core/content_title_core.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yuri300/features/novel/data/services/default_novel_chapter_sync_service.dart';
import 'package:yuri300/features/novel/domain/models/novel_chapter_sync_models.dart';
import 'package:yuri300/features/novel/domain/models/novel_source_models.dart';
import 'package:yuri300/features/novel/domain/models/novel_thread_models.dart';
import 'package:yuri300/features/novel/domain/repositories/novel_chapter_sync_repository.dart';
import 'package:yuri300/features/novel/domain/repositories/novel_source_state_repository.dart';
import 'package:yuri300/features/novel/domain/services/novel_chapter_directory_planner.dart';
import 'package:yuri300/features/novel/domain/services/novel_external_chapter_gateway.dart';
import 'package:yuri300/features/novel/domain/services/novel_sync_request_governor.dart';
import 'package:yamibo_forum_client/yamibo_forum_client_contracts.dart';

import '../test_support/novel_fake_episode_composer.dart';

/// Covers the 300X-first external chapter directory path: when the first
/// post links chapters hosted in other threads, those chapters are staged
/// directly; weak results fall back to the untouched author-floor crawl.
void main() {
  const firstPostHtml =
      '<p>简介</p><p>目录</p>'
      '<a href="thread-701-1-1.html">第1章 起风</a><br>'
      '<a href="thread-702-1-1.html">第2章 落雨</a><br>'
      '<a href="thread-703-1-1.html">第3章 听雪</a>';

  DefaultNovelChapterSyncService buildService({
    required _FakeGateway gateway,
    required NovelExternalChapterGateway externalGateway,
    required _FakeSyncRepository repository,
    _RecordingGovernor? governor,
  }) {
    return DefaultNovelChapterSyncService(
      threadGateway: gateway,
      governor: governor ?? _RecordingGovernor(),
      episodeComposer: const FakeEpisodeComposer(),
      directoryPlanner: const NovelChapterDirectoryPlanner(),
      externalChapterGateway: externalGateway,
      titleSanitizer: const DefaultNovelTitleSanitizer(),
      repository: repository,
      sourceStateRepository: _FakeSourceStateRepository(),
      clock: () => DateTime(2026, 12, 13),
      runIdFactory: (_, _) => 'run-directory',
    );
  }

  test(
    'external chapter directory stages chapters and skips the author crawl',
    () async {
      final gateway = _FakeGateway(<int, Future<ThreadDetailData> Function()>{
        1: () async => _page(
          posts: <ThreadPost>[
            _post(pid: '1', number: 1, isFirst: true, message: firstPostHtml),
          ],
        ),
      });
      final externalGateway = _FakeExternalChapterGateway(<String, ThreadPost?>{
        '701': _post(
          pid: '70101',
          number: 1,
          isFirst: true,
          message: '<p>第一章正文开场。后文</p>',
        ),
        '702': _post(
          pid: '70201',
          number: 1,
          isFirst: true,
          message: '<p>第二章正文开场。后文</p>',
        ),
        '703': _post(
          pid: '70301',
          number: 1,
          isFirst: true,
          message: '<p>第三章正文开场。后文</p>',
        ),
      });
      final repository = _FakeSyncRepository();
      final service = buildService(
        gateway: gateway,
        externalGateway: externalGateway,
        repository: repository,
      );
      addTearDown(service.dispose);

      final result = await service.synchronize(_request());

      // The author-floor crawl never runs; only the directory probe page 1.
      expect(gateway.calls.map((call) => call.page), <int>[1]);
      expect(externalGateway.requestedTids, <String>['701', '702', '703']);

      final stagedDrafts = repository.staged.expand((batch) => batch).toList();
      expect(stagedDrafts, hasLength(3));
      expect(stagedDrafts.map((draft) => draft.sourceTid), <String>[
        '701',
        '702',
        '703',
      ]);
      expect(stagedDrafts.map((draft) => draft.sourcePid), <String>[
        '70101',
        '70201',
        '70301',
      ]);
      expect(stagedDrafts.map((draft) => draft.orderIndex), <int>[0, 1, 2]);
      // The first-post directory anchors win over generated titles.
      expect(stagedDrafts.map((draft) => draft.episodeTitle), <String>[
        '第1章 起风',
        '第2章 落雨',
        '第3章 听雪',
      ]);

      expect(repository.discardCount, 0);
      expect(repository.promoteCount, 1);
      expect(result.fetchedPages, 1);
      expect(result.totalCount, 3);
      expect(result.checkpoint.lastCompletedAuthorPage, 1);
      expect(result.checkpoint.lastSeenPid, '70301');
    },
  );

  test('weak external directory results discard staging and fall back to the '
      'author-floor crawl', () async {
    final gateway = _FakeGateway(<int, Future<ThreadDetailData> Function()>{
      1: () async => _page(
        posts: <ThreadPost>[
          _post(pid: '1', number: 1, isFirst: true, message: firstPostHtml),
          _post(pid: '2', number: 2, message: '<p>第二章正文。后文</p>'),
        ],
      ),
    });
    // Only one of three chapters resolves: below the two-chapter floor.
    final externalGateway = _FakeExternalChapterGateway(<String, ThreadPost?>{
      '701': _post(
        pid: '70101',
        number: 1,
        isFirst: true,
        message: '<p>第一章正文开场。后文</p>',
      ),
      '702': null,
      '703': null,
    });
    final repository = _FakeSyncRepository();
    final service = buildService(
      gateway: gateway,
      externalGateway: externalGateway,
      repository: repository,
    );
    addTearDown(service.dispose);

    final result = await service.synchronize(_request());

    expect(externalGateway.requestedTids, <String>['701', '702', '703']);
    // The directory probe fetched page 1 and the crawl fallback reused it.
    expect(gateway.calls.map((call) => call.page), <int>[1]);
    expect(repository.discardCount, 1);
    expect(repository.beginCount, 2);
    expect(repository.promoteCount, 1);

    final stagedDrafts = repository.staged.expand((batch) => batch).toList();
    expect(stagedDrafts.map((draft) => draft.sourcePid), <String>['2']);
    expect(stagedDrafts.every((draft) => draft.sourceTid == '521519'), isTrue);
    expect(result.totalCount, 1);
    expect(result.checkpoint.lastCompletedAuthorPage, 1);
    expect(result.checkpoint.lastSeenPid, '2');
  });

  test(
    'a first post without an external directory keeps the crawl behavior',
    () async {
      final gateway = _FakeGateway(<int, Future<ThreadDetailData> Function()>{
        1: () async => _page(
          posts: <ThreadPost>[
            _post(
              pid: '1',
              number: 1,
              isFirst: true,
              message: '<p>简介</p><p>目录</p>',
            ),
            _post(pid: '2', number: 2, message: '<p>第一章正文。后文</p>'),
          ],
        ),
      });
      final externalGateway = _FakeExternalChapterGateway(
        const <String, ThreadPost?>{},
      );
      final repository = _FakeSyncRepository();
      final service = buildService(
        gateway: gateway,
        externalGateway: externalGateway,
        repository: repository,
      );
      addTearDown(service.dispose);

      final result = await service.synchronize(_request());

      expect(externalGateway.requestedTids, isEmpty);
      expect(gateway.calls.map((call) => call.page), <int>[1]);
      expect(
        repository.staged.expand((batch) => batch).map((e) => e.sourcePid),
        <String>['2'],
      );
      expect(result.totalCount, 1);
    },
  );

  test('tag directory topics stage chapters with their topic titles', () async {
    const tagFirstPostHtml =
        '<p>简介</p>'
        '<a href="misc.php?mod=tag&id=77">《测试小说》目录</a>';
    final gateway = _FakeGateway(<int, Future<ThreadDetailData> Function()>{
      1: () async => _page(
        posts: <ThreadPost>[
          _post(pid: '1', number: 1, isFirst: true, message: tagFirstPostHtml),
        ],
      ),
    });
    final externalGateway = _FakeExternalChapterGateway(
      <String, ThreadPost?>{
        '801': _post(
          pid: '80101',
          number: 1,
          isFirst: true,
          message: '<p>第一章正文开场。后文</p>',
        ),
        '802': _post(
          pid: '80201',
          number: 1,
          isFirst: true,
          message: '<p>第二章正文开场。后文</p>',
        ),
      },
      tagTopics: <String, List<NovelTagDirectoryTopic>>{
        '77': <NovelTagDirectoryTopic>[
          const NovelTagDirectoryTopic(tid: '801', title: '第1章 起风'),
          const NovelTagDirectoryTopic(tid: '802', title: '第2章 落雨'),
        ],
      },
    );
    final repository = _FakeSyncRepository();
    final service = buildService(
      gateway: gateway,
      externalGateway: externalGateway,
      repository: repository,
    );
    addTearDown(service.dispose);

    final result = await service.synchronize(_request());

    expect(externalGateway.requestedTagIds, <String>['77']);
    expect(externalGateway.requestedTids, <String>['801', '802']);
    // The tag directory staged everything; the crawl never ran.
    expect(gateway.calls.map((call) => call.page), <int>[1]);
    final stagedDrafts = repository.staged.expand((batch) => batch).toList();
    expect(stagedDrafts.map((draft) => draft.sourceTid), <String>[
      '801',
      '802',
    ]);
    expect(stagedDrafts.map((draft) => draft.episodeTitle), <String>[
      '第1章 起风',
      '第2章 落雨',
    ]);
    expect(result.totalCount, 2);
  });

  test(
    'incremental refresh fails honestly when the directory refresh fails',
    () async {
      final gateway = _FakeGateway(<int, Future<ThreadDetailData> Function()>{
        1: () async => _page(
          posts: <ThreadPost>[
            _post(pid: '1', number: 1, isFirst: true, message: firstPostHtml),
          ],
        ),
      });
      final externalGateway = _FakeExternalChapterGateway(
        const <String, ThreadPost?>{},
        failingTids: <String>{'701', '702', '703'},
      );
      final repository = _FakeSyncRepository();
      final service = buildService(
        gateway: gateway,
        externalGateway: externalGateway,
        repository: repository,
      );
      addTearDown(service.dispose);

      await expectLater(
        service.synchronize(
          NovelChapterSyncRequest(
            novelId: 'novel:55:521519',
            tid: '521519',
            publisherId: '406769',
            mode: NovelChapterSyncMode.incremental,
            checkpoint: NovelChapterSyncCheckpoint(
              novelId: 'novel:55:521519',
              publisherId: '406769',
              lastCompletedAuthorPage: 1,
              lastSeenPid: '70301',
              completedAt: DateTime(2026, 12, 12),
            ),
          ),
        ),
        throwsA(isA<NovelChapterSyncException>()),
      );
      // The misleading page-one crawl never ran and nothing was promoted.
      expect(gateway.calls.map((call) => call.page), <int>[1]);
      expect(repository.promoteCount, 0);
    },
  );

  test(
    'zero-chapter directory failure surfaces the load-failure digest',
    () async {
      final gateway = _FakeGateway(<int, Future<ThreadDetailData> Function()>{
        1: () async => _page(
          posts: <ThreadPost>[
            _post(pid: '1', number: 1, isFirst: true, message: firstPostHtml),
          ],
        ),
      });
      // Every chapter reference fails: the zero-chapter error must explain
      // why instead of a bare "no chapters" (login wall vs. parser vs. WAF).
      final externalGateway = _FakeExternalChapterGateway(
        const <String, ThreadPost?>{},
        failingTids: <String>{'701', '702', '703'},
      );
      final repository = _FakeSyncRepository();
      final service = buildService(
        gateway: gateway,
        externalGateway: externalGateway,
        repository: repository,
      );
      addTearDown(service.dispose);

      await expectLater(
        service.synchronize(_request()),
        throwsA(
          isA<NovelChapterSyncException>().having(
            (error) => error.detail,
            'detail',
            allOf(
              contains('No valid publisher chapters were found.'),
              contains('Directory refs 3'),
              contains('chapter thread 701 unavailable'),
            ),
          ),
        ),
      );
      expect(repository.promoteCount, 0);
    },
  );

  test(
    'HTML first-page discovery bypasses the author API probe entirely',
    () async {
      final gateway = _FakeGateway(<int, Future<ThreadDetailData> Function()>{
        1: () async => _page(
          posts: <ThreadPost>[
            _post(pid: '1', number: 1, isFirst: true, message: firstPostHtml),
          ],
        ),
      });
      final externalGateway = _FakeExternalChapterGateway(
        <String, ThreadPost?>{
          '701': _post(
            pid: '70101',
            number: 1,
            isFirst: true,
            message: '<p>第一章正文开场。后文</p>',
          ),
          '702': _post(
            pid: '70201',
            number: 1,
            isFirst: true,
            message: '<p>第二章正文开场。后文</p>',
          ),
          '703': _post(
            pid: '70301',
            number: 1,
            isFirst: true,
            message: '<p>第三章正文开场。后文</p>',
          ),
        },
        firstPages: <String, ThreadDetailData>{
          '521519': _page(
            posts: <ThreadPost>[
              _post(pid: '1', number: 1, isFirst: true, message: firstPostHtml),
            ],
          ),
        },
      );
      final repository = _FakeSyncRepository();
      final governor = _RecordingGovernor();
      final service = buildService(
        gateway: gateway,
        externalGateway: externalGateway,
        repository: repository,
        governor: governor,
      );
      addTearDown(service.dispose);

      final result = await service.synchronize(_request());

      // 300X discovery: the plain HTML page feeds the planner, so the
      // author-filtered API is never probed and the legacy governor never
      // wakes for the primary chain.
      expect(externalGateway.requestedFirstPageTids, <String>['521519']);
      expect(gateway.calls, isEmpty);
      expect(governor.scheduleCount, 0);
      expect(externalGateway.requestedTids, <String>['701', '702', '703']);
      expect(result.totalCount, 3);
    },
  );

  test('directory anchors carrying a pid fetch chapters through the redirect '
      'locator instead of scanning whole threads', () async {
    const anchoredDirectoryHtml =
        '<p>目录</p>'
        '<a href="forum.php?mod=viewthread&tid=701&pid=70101">第1章 起风</a><br>'
        '<a href="forum.php?mod=viewthread&tid=702&pid=70201">第2章 落雨</a>';
    final gateway = _FakeGateway(<int, Future<ThreadDetailData> Function()>{
      1: () async => _page(
        posts: <ThreadPost>[
          _post(
            pid: '1',
            number: 1,
            isFirst: true,
            message: anchoredDirectoryHtml,
          ),
        ],
      ),
    });
    final externalGateway = _FakeExternalChapterGateway(
      const <String, ThreadPost?>{},
      firstPages: <String, ThreadDetailData>{
        '521519': _page(
          posts: <ThreadPost>[
            _post(
              pid: '1',
              number: 1,
              isFirst: true,
              message: anchoredDirectoryHtml,
            ),
          ],
        ),
      },
      anchoredLoads: <String, NovelExternalChapterLoad?>{
        '701:70101': NovelExternalChapterLoad(
          firstPost: _post(
            pid: '70101',
            number: 1,
            isFirst: true,
            message: '<p>第一章正文开场。后文</p>',
          ),
        ),
        '702:70201': NovelExternalChapterLoad(
          firstPost: _post(
            pid: '70201',
            number: 1,
            isFirst: true,
            message: '<p>第二章正文开场。后文</p>',
          ),
        ),
      },
    );
    final repository = _FakeSyncRepository();
    final service = buildService(
      gateway: gateway,
      externalGateway: externalGateway,
      repository: repository,
    );
    addTearDown(service.dispose);

    final result = await service.synchronize(_request());

    // One findpost redirect per anchored chapter; never a full-thread
    // scan, and the directory staged everything without the crawl.
    expect(externalGateway.requestedAnchors, <String>[
      '701:70101',
      '702:70201',
    ]);
    expect(externalGateway.requestedTids, isEmpty);
    expect(gateway.calls, isEmpty);
    final stagedDrafts = repository.staged.expand((batch) => batch).toList();
    expect(stagedDrafts.map((draft) => draft.sourceTid), <String>[
      '701',
      '702',
    ]);
    expect(stagedDrafts.map((draft) => draft.episodeTitle), <String>[
      '第1章 起风',
      '第2章 落雨',
    ]);
    expect(result.totalCount, 2);
  });

  test('anchored chapters degrade to the full-thread scan when the locator '
      'refuses', () async {
    const anchoredDirectoryHtml =
        '<p>目录</p>'
        '<a href="forum.php?mod=viewthread&tid=701&pid=70101">第1章 起风</a><br>'
        '<a href="forum.php?mod=viewthread&tid=702&pid=70201">第2章 落雨</a>';
    final gateway = _FakeGateway(<int, Future<ThreadDetailData> Function()>{
      1: () async => _page(
        posts: <ThreadPost>[
          _post(
            pid: '1',
            number: 1,
            isFirst: true,
            message: anchoredDirectoryHtml,
          ),
        ],
      ),
    });
    // anchoredLoads stays empty: every anchor lookup returns null, the
    // production shape of a locator refusal.
    final externalGateway = _FakeExternalChapterGateway(
      <String, ThreadPost?>{
        '701': _post(
          pid: '70101',
          number: 1,
          isFirst: true,
          message: '<p>第一章正文开场。后文</p>',
        ),
        '702': _post(
          pid: '70201',
          number: 1,
          isFirst: true,
          message: '<p>第二章正文开场。后文</p>',
        ),
      },
      firstPages: <String, ThreadDetailData>{
        '521519': _page(
          posts: <ThreadPost>[
            _post(
              pid: '1',
              number: 1,
              isFirst: true,
              message: anchoredDirectoryHtml,
            ),
          ],
        ),
      },
    );
    final repository = _FakeSyncRepository();
    final service = buildService(
      gateway: gateway,
      externalGateway: externalGateway,
      repository: repository,
    );
    addTearDown(service.dispose);

    final result = await service.synchronize(_request());

    expect(externalGateway.requestedAnchors, <String>[
      '701:70101',
      '702:70201',
    ]);
    // The refusal degrades each chapter to the untouched scan path.
    expect(externalGateway.requestedTids, <String>['701', '702']);
    expect(result.totalCount, 2);
  });

  test('inline directory supplement fetches floors the author crawl missed', () async {
    const inlineDirectoryHtml =
        '<p>目录</p>'
        '<a href="forum.php?mod=redirect&goto=findpost&ptid=521519&pid=5001">第1章 起风</a><br>'
        '<a href="forum.php?mod=redirect&goto=findpost&ptid=521519&pid=5002">第2章 落雨</a>';
    // Floor 5002 was posted by a renamed account: the author-filtered
    // crawl hides it, but the directory still vouches for it by pid and
    // the 300X anchor channel resolves it.
    final gateway = _FakeGateway(<int, Future<ThreadDetailData> Function()>{
      1: () async => _page(
        posts: <ThreadPost>[
          _post(
            pid: '1',
            number: 1,
            isFirst: true,
            message: inlineDirectoryHtml,
          ),
          _post(pid: '5001', number: 2, message: '<p>第一章正文开场。后文</p>'),
        ],
      ),
    });
    final externalGateway = _FakeExternalChapterGateway(
      const <String, ThreadPost?>{},
      firstPages: <String, ThreadDetailData>{
        '521519': _page(
          posts: <ThreadPost>[
            _post(
              pid: '1',
              number: 1,
              isFirst: true,
              message: inlineDirectoryHtml,
            ),
            _post(pid: '5001', number: 2, message: '<p>第一章正文开场。后文</p>'),
          ],
        ),
      },
      anchoredLoads: <String, NovelExternalChapterLoad?>{
        '521519:5002': NovelExternalChapterLoad(
          firstPost: _post(
            pid: '5002',
            number: 3,
            message: '<p>第二章正文开场。后文</p>',
          ),
        ),
      },
    );
    final repository = _FakeSyncRepository();
    final service = buildService(
      gateway: gateway,
      externalGateway: externalGateway,
      repository: repository,
    );
    addTearDown(service.dispose);

    final result = await service.synchronize(_request());

    // The crawl found floor 5001; the supplement resolved floor 5002
    // through its directory anchor instead of losing the chapter.
    expect(externalGateway.requestedAnchors, contains('521519:5002'));
    final stagedDrafts = repository.staged.expand((batch) => batch).toList();
    expect(stagedDrafts.map((draft) => draft.sourcePid), <String>[
      '5001',
      '5002',
    ]);
    expect(stagedDrafts.map((draft) => draft.episodeTitle), <String>[
      '第1章 起风',
      '第2章 落雨',
    ]);
    expect(result.totalCount, 2);
  });

  test(
    'supplement skips a directory anchor whose chapter body the crawl already staged',
    () async {
      // Chapter "第1章 起风" is anchored at pid 6001, but its body floor is
      // 6002. The author crawl stages 6002, so seenPids holds 6002 but never
      // 6001. Without the duplicate guard the supplement would re-fetch 6001
      // and emit the same chapter a second time — the duplicate-目录 regression.
      const directoryHtml =
          '<p>目录</p>'
          '<a href="forum.php?mod=redirect&goto=findpost&ptid=521519&pid=6001">第1章 起风</a>';
      final gateway = _FakeGateway(<int, Future<ThreadDetailData> Function()>{
        1: () async => _page(
          posts: <ThreadPost>[
            _post(
              pid: '1',
              number: 1,
              isFirst: true,
              message: directoryHtml,
            ),
            _post(
              pid: '6002',
              number: 2,
              message: '<p>第一章正文开场。后文</p>',
            ),
          ],
        ),
      });
      final externalGateway = _FakeExternalChapterGateway(
        const <String, ThreadPost?>{},
        firstPages: <String, ThreadDetailData>{
          '521519': _page(
            posts: <ThreadPost>[
              _post(
                pid: '1',
                number: 1,
                isFirst: true,
                message: directoryHtml,
              ),
              _post(
                pid: '6002',
                number: 2,
                message: '<p>第一章正文开场。后文</p>',
              ),
            ],
          ),
        },
        anchoredLoads: <String, NovelExternalChapterLoad?>{
          '521519:6001': NovelExternalChapterLoad(
            firstPost: _post(
              pid: '6001',
              number: 1,
              message: '<p>第1章 起风</p>',
            ),
            sameAuthorContinuations: <ThreadPost>[
              _post(
                pid: '6002',
                number: 2,
                message: '<p>第一章正文开场。后文</p>',
              ),
            ],
          ),
        },
      );
      final repository = _FakeSyncRepository();
      final service = buildService(
        gateway: gateway,
        externalGateway: externalGateway,
        repository: repository,
      );
      addTearDown(service.dispose);

      final result = await service.synchronize(_request());

      // The crawl staged the chapter body (6002); the supplement must not
      // re-emit the same chapter through its directory anchor (6001).
      final stagedDrafts = repository.staged.expand((batch) => batch).toList();
      expect(
        stagedDrafts.map((draft) => draft.sourcePid),
        isNot(contains('6001')),
      );
      expect(stagedDrafts.map((draft) => draft.sourcePid), contains('6002'));
      expect(result.totalCount, greaterThanOrEqualTo(1));
    },
  );
}

NovelChapterSyncRequest _request() {
  return const NovelChapterSyncRequest(
    novelId: 'novel:55:521519',
    tid: '521519',
    publisherId: '406769',
    mode: NovelChapterSyncMode.initialFull,
  );
}

ThreadDetailData _page({
  required List<ThreadPost> posts,
  int replies = 0,
  String subject = '测试小说',
}) {
  return ThreadDetailData(
    tid: '521519',
    fid: '55',
    subject: subject,
    author: 'INCSKY16',
    replies: replies,
    views: 1,
    currentPage: 1,
    perPage: 200,
    posts: posts,
  );
}

ThreadPost _post({
  required String pid,
  required int number,
  required String message,
  String authorId = '406769',
  bool isFirst = false,
}) {
  return ThreadPost(
    pid: pid,
    author: 'INCSKY16',
    authorId: authorId,
    message: message,
    number: number,
    isFirst: isFirst,
    dateline: '2026-12-13',
  );
}

class _GatewayCall {
  const _GatewayCall({
    required this.authorId,
    required this.page,
    required this.postsPerPage,
  });

  final String authorId;
  final int page;
  final int postsPerPage;
}

class _FakeGateway implements NovelThreadGateway {
  _FakeGateway(this.responses);

  final Map<int, Future<ThreadDetailData> Function()> responses;
  final List<_GatewayCall> calls = <_GatewayCall>[];

  @override
  Future<ThreadDetailData> loadAuthorPostsPage({
    required String tid,
    required String authorId,
    required int page,
    int postsPerPage = 200,
  }) {
    calls.add(
      _GatewayCall(authorId: authorId, page: page, postsPerPage: postsPerPage),
    );
    return responses[page]!();
  }
}

class _FakeExternalChapterGateway implements NovelExternalChapterGateway {
  _FakeExternalChapterGateway(
    this.posts, {
    this.tagTopics = const {},
    this.failingTids = const {},
    this.firstPages = const {},
    this.anchoredLoads = const {},
    this.threadPages = const {},
  });

  final Map<String, ThreadPost?> posts;
  final Map<String, List<NovelTagDirectoryTopic>> tagTopics;
  final Set<String> failingTids;

  /// tid → plain first page for the HTML discovery channel. Absent tids
  /// simulate an unavailable HTML channel so discovery degrades to the
  /// author-API probe (the pre-300X path the older tests exercise).
  final Map<String, ThreadDetailData> firstPages;

  /// "tid:pid" → anchored load for the findpost redirect channel. Absent
  /// keys return null so the chapter loop falls back to the full-thread
  /// scan, exactly like a locator refusal in production.
  final Map<String, NovelExternalChapterLoad?> anchoredLoads;

  /// tid → every mobile HTML page for the `_loadFullThread` scan channel.
  /// Absent tids make page loads throw, so the scan aborts and tests that do
  /// not exercise the full scan are unaffected.
  final Map<String, List<ThreadDetailData>> threadPages;
  final List<String> requestedTids = <String>[];
  final List<String> requestedTagIds = <String>[];
  final List<String> requestedFirstPageTids = <String>[];
  final List<String> requestedAnchors = <String>[];
  final List<String> requestedThreadPages = <String>[];

  @override
  Future<ThreadDetailData> loadThreadFirstPage({required String tid}) async {
    requestedFirstPageTids.add(tid);
    final page = firstPages[tid];
    if (page == null) {
      throw StateError('html first page unavailable for $tid');
    }
    return page;
  }

  @override
  Future<ThreadDetailData> loadThreadPage({
    required String tid,
    required int page,
  }) async {
    requestedThreadPages.add('$tid:$page');
    final pages = threadPages[tid];
    if (pages == null || page < 1 || page > pages.length) {
      throw StateError('html thread page unavailable for $tid:$page');
    }
    return pages[page - 1];
  }

  @override
  Future<NovelExternalChapterLoad?> loadChapterThreadByPost({
    required String tid,
    required String pid,
  }) async {
    requestedAnchors.add('$tid:$pid');
    return anchoredLoads['$tid:$pid'];
  }

  @override
  Future<NovelExternalChapterLoad?> loadChapterThread({
    required String tid,
  }) async {
    requestedTids.add(tid);
    if (failingTids.contains(tid)) {
      throw StateError('chapter thread $tid unavailable');
    }
    final post = posts[tid];
    return post == null ? null : NovelExternalChapterLoad(firstPost: post);
  }

  @override
  Future<List<NovelTagDirectoryTopic>> loadTagDirectoryTopics({
    required String tagId,
  }) async {
    requestedTagIds.add(tagId);
    return tagTopics[tagId] ?? const <NovelTagDirectoryTopic>[];
  }
}

class _RecordingGovernor implements NovelSyncRequestGovernor {
  int scheduleCount = 0;

  @override
  Future<T> schedule<T>(Future<T> Function() request) {
    scheduleCount++;
    return request();
  }
}

class _FakeSyncRepository implements NovelChapterSyncRepository {
  int beginCount = 0;
  int promoteCount = 0;
  int discardCount = 0;
  final List<List<NovelEpisodeDraft>> staged = <List<NovelEpisodeDraft>>[];
  String? sourceTitle;

  @override
  Future<void> beginRun({
    required String runId,
    required String novelId,
    required NovelChapterSyncMode mode,
  }) async {
    beginCount++;
  }

  @override
  Future<void> stageEpisodes({
    required String runId,
    required List<NovelEpisodeDraft> episodes,
  }) async {
    staged.add(List<NovelEpisodeDraft>.of(episodes));
  }

  @override
  Future<NovelChapterSyncResult> promote({
    required String runId,
    required NovelChapterSyncRequest request,
    required NovelChapterSyncCheckpoint checkpoint,
    required int fetchedPages,
    String? sourceTitle,
  }) async {
    promoteCount++;
    this.sourceTitle = sourceTitle;
    final count = staged.expand((batch) => batch).length;
    return NovelChapterSyncResult(
      mode: request.mode,
      fetchedPages: fetchedPages,
      insertedCount: count,
      updatedCount: 0,
      totalCount: count,
      checkpoint: checkpoint,
    );
  }

  @override
  Future<void> discardRun(String runId) async {
    discardCount++;
    // Mirror the real repository: discarded staging must not promote.
    staged.clear();
  }
}

class _FakeSourceStateRepository implements NovelSourceStateRepository {
  NovelChapterHydrationState? lastState;

  @override
  Future<NovelSourceState?> getSourceState({required String novelId}) async =>
      null;

  @override
  Future<void> saveCheckpoint(NovelChapterSyncCheckpoint checkpoint) async {}

  @override
  Future<void> saveMetadata(NovelSourceMetadata metadata) async {}

  @override
  Future<void> setHydrationState({
    required String novelId,
    required NovelChapterHydrationState state,
    String? lastError,
    DateTime? chaptersHydratedAt,
  }) async {
    lastState = state;
  }
}
