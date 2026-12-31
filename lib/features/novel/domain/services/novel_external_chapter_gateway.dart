import 'package:yamibo_forum_client/yamibo_forum_client_contracts.dart';

/// A chapter thread loaded from a novel's external chapter directory.
///
/// [sameAuthorContinuations] carries the remaining first-page floors written
/// by the chapter's own author: 300X treats consecutive author floors as one
/// chapter, and the page-one limit keeps this to a single request per thread.
final class NovelExternalChapterLoad {
  const NovelExternalChapterLoad({
    required this.firstPost,
    this.sameAuthorContinuations = const <ThreadPost>[],
  });

  final ThreadPost firstPost;
  final List<ThreadPost> sameAuthorContinuations;
}

/// One topic listed by a tag directory page (misc.php?mod=tag).
final class NovelTagDirectoryTopic {
  const NovelTagDirectoryTopic({required this.tid, required this.title});

  final String tid;
  final String title;
}

/// Loads chapter threads and tag directories linked from a novel's first
/// post. Failures surface as errors so the sync layer can degrade to the
/// author-floor crawl instead of staging partial evidence.
abstract interface class NovelExternalChapterGateway {
  /// Loads a chapter thread's first post plus its same-author continuations.
  ///
  /// Returns null when the thread exposes no posts at all.
  Future<NovelExternalChapterLoad?> loadChapterThread({required String tid});

  /// 300X anchor mode: resolves [pid] inside thread [tid] through the
  /// findpost redirect (one request) and reads the landing page it points
  /// at. Chapters discovered with an anchor pid are fetched this way
  /// instead of scanning the whole thread page by page.
  ///
  /// Returns null when the locator refuses the request or the landing page
  /// no longer carries the anchored floor, so the caller can degrade to
  /// [loadChapterThread].
  Future<NovelExternalChapterLoad?> loadChapterThreadByPost({
    required String tid,
    required String pid,
  });

  /// Loads the plain (unfiltered) mobile viewthread first page of [tid].
  ///
  /// 300X's discovery channel: the page renders whenever the thread itself
  /// is readable, including readperm-restricted threads where the
  /// author-filtered API answers with a permission stub instead of posts.
  Future<ThreadDetailData> loadThreadFirstPage({required String tid});

  /// Loads one specific mobile viewthread page of [tid] (1-based).
  ///
  /// 300X's `_loadFullThread` walks every page of the thread through this
  /// channel and collects the original poster's floors as chapters. It is the
  /// reliable fallback when the author-filtered API answers with a permission
  /// stub or empty pages, because the plain viewthread renders whenever the
  /// thread itself is readable.
  Future<ThreadDetailData> loadThreadPage({
    required String tid,
    required int page,
  });

  /// Loads every topic listed by a tag directory, following pagination.
  Future<List<NovelTagDirectoryTopic>> loadTagDirectoryTopics({
    required String tagId,
  });
}
