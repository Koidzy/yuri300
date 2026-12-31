import 'dart:developer' as developer;

import 'package:yuri300/features/novel/data/models/novel_models.dart';
import 'package:yuri300/features/novel/domain/models/novel_thread_models.dart';
import 'package:yuri300/features/novel/data/repositories/novel_repository.dart';
import 'package:yuri300/features/novel/domain/services/novel_chapter_on_demand_fetch_service.dart';
import 'package:yuri300/features/novel/domain/services/novel_episode_composer.dart';
import 'package:yuri300/features/novel/domain/services/novel_external_chapter_gateway.dart';

/// [NovelChapterOnDemandFetchService] 的默认实现：复用同步主链的
/// gateway（锚点单请求 / 整线程扫描）与 episode composer（附件解析、
/// 权限壳过滤），但只把单章正文直写本地，不进入批量 staging。
final class DefaultNovelChapterOnDemandFetchService
    implements NovelChapterOnDemandFetchService {
  const DefaultNovelChapterOnDemandFetchService({
    required NovelExternalChapterGateway gateway,
    required NovelEpisodeComposer episodeComposer,
    required NovelChapterContentWriter? contentWriter,
  }) : _gateway = gateway,
       _episodeComposer = episodeComposer,
       _contentWriter = contentWriter;

  final NovelExternalChapterGateway _gateway;
  final NovelEpisodeComposer _episodeComposer;
  final NovelChapterContentWriter? _contentWriter;

  @override
  Future<bool> fetchAndPersistEpisode(NovelEpisodeItem episode) async {
    final writer = _contentWriter;
    if (writer == null) {
      // Repository without single-chapter write support (e.g. a test fake):
      // there is nowhere honest to persist into, so report the fetch as
      // unavailable and let the caller fall back to the missing state.
      return false;
    }
    final tid = episode.sourceTid.trim();
    if (tid.isEmpty) {
      return false;
    }
    final load = await _loadChapter(tid: tid, pid: episode.sourcePid);
    if (load == null) {
      return false;
    }
    final post = load.firstPost;
    // The anchored chapter floor's author is the effective publisher. 300X
    // identifies the author by name and never requires a uid; when this
    // floor's uid link fails to parse (markup drift) the old uid-only check
    // bailed here and the chapter surfaced as "no body". Fall back to the
    // author name so the composer's non-empty publisher check passes and the
    // body still lands; only a floor with neither uid nor name is unusable.
    var publisherId = post.authorId.trim();
    if (publisherId.isEmpty) {
      publisherId = post.author.trim();
    }
    if (publisherId.isEmpty) {
      return false;
    }
    final drafts = _episodeComposer.compose(
      novelId: episode.novelId,
      tid: tid,
      publisherId: publisherId,
      post: post,
      sameAuthorContinuations: load.sameAuthorContinuations,
      titleOverride: episode.episodeTitle,
      firstPostIsChapter: true,
      authorFilteredPage: 1,
      orderIndexStart: episode.orderIndex,
    );
    if (drafts.isEmpty) {
      // Empty or permission-shell body: nothing honest to persist.
      return false;
    }
    // Only persist a draft that is provably this chapter: an exact episodeId
    // match, or (for whole-post chapters) the single draft anchored at this
    // episode's own source floor. Writing an arbitrary drafts.first would
    // attach another chapter's body to this row (wrong text, or a body that
    // does not render at all).
    final exact = drafts.where((c) => c.episodeId == episode.episodeId);
    final NovelEpisodeDraft? draft = exact.isNotEmpty
        ? exact.first
        : (drafts.length == 1 &&
                  drafts.first.episodeId.endsWith(':-1') &&
                  drafts.first.sourcePid.trim() ==
                      (episode.sourcePid ?? '').trim())
              ? drafts.first
              : null;
    if (draft == null) {
      return false;
    }
    await writer.upsertChapterContent(
      episodeId: episode.episodeId,
      rawHtml: draft.rawHtml,
      plainText: draft.plainText,
      paragraphs: draft.paragraphs,
    );
    return true;
  }

  /// Mirrors the sync service's primary chain: an anchored pid resolves
  /// through the single-request findpost redirect, otherwise the whole
  /// chapter thread is scanned. Returns null (never throws) when the source
  /// yields nothing, so one broken chapter only fails this one fetch.
  Future<NovelExternalChapterLoad?> _loadChapter({
    required String tid,
    required String? pid,
  }) async {
    try {
      final normalizedPid = pid?.trim();
      if (normalizedPid != null && normalizedPid.isNotEmpty) {
        final anchored = await _gateway.loadChapterThreadByPost(
          tid: tid,
          pid: normalizedPid,
        );
        if (anchored != null) {
          return anchored;
        }
      }
      return await _gateway.loadChapterThread(tid: tid);
    } catch (error, stackTrace) {
      developer.log(
        'On-demand chapter fetch failed',
        name: 'NovelChapterFetch',
        error: error,
        stackTrace: stackTrace,
      );
      return null;
    }
  }
}