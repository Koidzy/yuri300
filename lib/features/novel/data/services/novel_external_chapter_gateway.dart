import 'package:yuri300/features/novel/domain/services/novel_external_chapter_gateway.dart';
import 'package:yamibo_forum_client/yamibo_forum_client.dart';

final class ClientNovelExternalChapterGateway
    implements NovelExternalChapterGateway {
  const ClientNovelExternalChapterGateway(
    this._client,
    this._tagDirectory, {
    this.chapterThreadPageCooldown = const Duration(milliseconds: 80),
    this.maxChapterThreadPages = 30,
    Future<void> Function(Duration duration)? delay,
  }) : _delay = delay ?? Future<void>.delayed;

  final YamiboForumClient _client;
  final ForumTagDirectoryRepository? _tagDirectory;

  /// Pacing between the extra page requests a multi-page chapter thread
  /// needs. The sync governor paces whole chapter loads; this keeps the
  /// intra-thread follow-up pages from firing as a burst.
  final Duration chapterThreadPageCooldown;

  /// Defensive cap for one chapter thread's pagination. Mobile viewthread
  /// pages hold ~20 posts, so 30 pages means a ~600-post chapter — far
  /// beyond any real Yamibo chapter; reaching it ends the follow-up loop
  /// instead of spinning forever.
  final int maxChapterThreadPages;

  final Future<void> Function(Duration duration) _delay;

  /// Defensive cap for tag directory pagination (300X caps at 100 pages;
  /// novel chapters rarely exceed this and each page costs a request).
  static const int _maxTagDirectoryPages = 100;

  @override
  Future<NovelExternalChapterLoad?> loadChapterThread({
    required String tid,
  }) async {
    final data = await _fetchThreadPage(tid: tid, page: 1);
    if (data.posts.isEmpty) {
      return null;
    }
    ThreadPost firstPost = data.posts.first;
    for (final post in data.posts) {
      if (post.isFirst || post.number == 1) {
        firstPost = post;
        break;
      }
    }
    // 300X merges consecutive floors by the same author into one chapter.
    // A chapter thread can span several mobile pages; following pagination
    // keeps continuation floors past page one from being silently dropped
    // (the truncation 300X never had, because it pages the author view to
    // the end).
    final authorId = firstPost.authorId.trim();
    // 300X matches continuation floors by author *name*; uid-only matching
    // drops the whole body whenever the uid fails to parse. Keep uid as the
    // primary signal and the name as fallback so chapters 300X loads stay
    // loadable here even when markup drifts the uid link.
    final authorName = firstPost.author.trim();
    final continuations = <ThreadPost>[];
    final seenPids = <String>{
      if (firstPost.pid.trim().isNotEmpty) firstPost.pid.trim(),
    };
    var runEnded = false;
    void collectContinuations(ThreadDetailData page) {
      if (runEnded || (authorId.isEmpty && authorName.isEmpty)) {
        return;
      }
      for (final post in page.posts) {
        if (identical(post, firstPost) || post.number <= firstPost.number) {
          continue;
        }
        final pid = post.pid.trim();
        if (pid.isNotEmpty && !seenPids.add(pid)) {
          continue;
        }
        final sameAuthor =
            (authorId.isNotEmpty && post.authorId.trim() == authorId) ||
            (authorName.isNotEmpty && post.author.trim() == authorName);
        if (sameAuthor) {
          continuations.add(post);
          continue;
        }
        // 章节正文 = 首楼 + 紧随其后的同作者连楼。一旦出现其他楼层的回复，
        // 这一章的连楼已经结束，后面页面不会再属于本章：立刻停止翻页。
        // 旧实现会一路翻到 maxChapterThreadPages（30 页 × 500ms 冷却），
        // 是长目录同步动辄几分钟的主要原因。
        runEnded = true;
        return;
      }
    }

    collectContinuations(data);
    var pageData = data;
    var page = 1;
    while (pageData.hasMore && page < maxChapterThreadPages && !runEnded) {
      page++;
      await _delay(chapterThreadPageCooldown);
      pageData = await _fetchThreadPage(tid: tid, page: page);
      collectContinuations(pageData);
    }
    return NovelExternalChapterLoad(
      firstPost: firstPost,
      sameAuthorContinuations: List<ThreadPost>.unmodifiable(continuations),
    );
  }

  Future<ThreadDetailData> _fetchThreadPage({
    required String tid,
    required int page,
  }) async {
    final result = await _client.loadThreadDetail(tid: tid, page: page);
    if (result case DataReadFailure<
      ThreadDetailData,
      ThreadDetailReadCapabilities
    >(:final diagnosticMessage)) {
      throw StateError(diagnosticMessage);
    }
    return (result
        as DataReadSuccess<ThreadDetailData, ThreadDetailReadCapabilities>).data;
  }

  @override
  Future<List<NovelTagDirectoryTopic>> loadTagDirectoryTopics({
    required String tagId,
  }) async {
    final repository = _tagDirectory;
    final normalizedTagId = tagId.trim();
    if (repository == null || normalizedTagId.isEmpty) {
      return const <NovelTagDirectoryTopic>[];
    }
    final topics = <NovelTagDirectoryTopic>[];
    var page = 1;
    while (page <= _maxTagDirectoryPages) {
      final result = await repository.load(
        ForumTagDirectoryQuery(tagId: normalizedTagId, page: page),
      );
      if (result case DataReadFailure<
        ForumTagDirectoryData,
        ForumTagDirectoryReadCapabilities
      >(:final diagnosticMessage)) {
        throw StateError(diagnosticMessage);
      }
      final data =
          (result
                  as DataReadSuccess<
                    ForumTagDirectoryData,
                    ForumTagDirectoryReadCapabilities
                  >)
              .data;
      for (final topic in data.topics) {
        final topicTid = topic.tid.trim();
        if (topicTid.isNotEmpty) {
          topics.add(
            NovelTagDirectoryTopic(tid: topicTid, title: topic.title.trim()),
          );
        }
      }
      // An empty page ends the directory even if pagination hints at more:
      // extra empty pages would only burn governed requests.
      if (data.topics.isEmpty) {
        break;
      }
      final pagination = data.pagination;
      final hasNext =
          pagination.hasNext ??
          (pagination.totalPages != null && page < pagination.totalPages!);
      if (!hasNext) {
        break;
      }
      page++;
    }
    return topics;
  }

  @override
  Future<ThreadDetailData> loadThreadFirstPage({required String tid}) {
    return _fetchThreadPage(tid: tid, page: 1);
  }

  @override
  Future<ThreadDetailData> loadThreadPage({
    required String tid,
    required int page,
  }) {
    return _fetchThreadPage(tid: tid, page: page);
  }

  @override
  Future<NovelExternalChapterLoad?> loadChapterThreadByPost({
    required String tid,
    required String pid,
  }) async {
    final normalizedTid = tid.trim();
    final normalizedPid = pid.trim();
    if (normalizedTid.isEmpty || normalizedPid.isEmpty) {
      return null;
    }
    final landing = await _loadLandingPage(
      tid: normalizedTid,
      pid: normalizedPid,
    );
    if (landing == null) {
      return null;
    }
    final (data, landingPage) = landing;
    ThreadPost? anchorPost;
    for (final post in data.posts) {
      if (post.pid.trim() == normalizedPid) {
        anchorPost = post;
        break;
      }
    }
    if (anchorPost == null) {
      // The landing page no longer carries the anchored floor (moved or
      // deleted): let the caller degrade to the full-thread scan.
      return null;
    }
    // Captured by the closure below: a mutable nullable local does not stay
    // promoted inside closures, so read the verified value into a final.
    final anchor = anchorPost;
    // 300X merges consecutive floors by the same author into one chapter.
    // The anchored floor is the chapter head; later author floors on the
    // landing page continue it.
    final authorId = anchor.authorId.trim();
    // 300X matches continuation floors by author *name*; uid-only matching
    // drops the whole body whenever the uid fails to parse. Keep uid as the
    // primary signal and the name as fallback so chapters 300X loads stay
    // loadable here even when markup drifts the uid link.
    final authorName = anchor.author.trim();
    final continuations = <ThreadPost>[];
    final seenPids = <String>{normalizedPid};
    void collect(ThreadDetailData page) {
      if (authorId.isEmpty && authorName.isEmpty) {
        return;
      }
      for (final post in page.posts) {
        final postPid = post.pid.trim();
        if (postPid.isNotEmpty && !seenPids.add(postPid)) {
          continue;
        }
        final sameAuthor =
            (authorId.isNotEmpty && post.authorId.trim() == authorId) ||
            (authorName.isNotEmpty && post.author.trim() == authorName);
        if (post.number <= anchor.number || !sameAuthor) {
          continue;
        }
        continuations.add(post);
      }
    }

    collect(data);
    // 300X reads one landing page per anchored chapter. Yuri300 keeps its
    // bounded follow-up only when the author's run reaches the page edge,
    // so single-floor chapters (the common case) still cost one request.
    var pageData = data;
    var page = landingPage;
    while (pageData.hasMore &&
        page < maxChapterThreadPages &&
        _lastPostAuthorIs(
          pageData,
          authorId: authorId,
          authorName: authorName,
        )) {
      page++;
      await _delay(chapterThreadPageCooldown);
      pageData = await _fetchThreadPage(tid: normalizedTid, page: page);
      collect(pageData);
    }
    return NovelExternalChapterLoad(
      firstPost: anchor,
      sameAuthorContinuations: List<ThreadPost>.unmodifiable(continuations),
    );
  }

  /// Resolves the anchored floor through the post-locator redirect (300X's
  /// chapter request) and reads the landing page. The locator's one-use
  /// handoff carries the parsed page so a hit costs a single request; when
  /// no handoff is available the landing page is fetched normally.
  ///
  /// Returns null when the locator refuses (unsupported source, transport
  /// error, view unconfirmed), so the caller can degrade to the full-thread
  /// scan instead of failing the chapter.
  Future<(ThreadDetailData, int)?> _loadLandingPage({
    required String tid,
    required String pid,
  }) async {
    try {
      final result = await _client.locatePost(
        ThreadPostLocationQuery(tid: tid, pid: pid),
      );
      if (result case DataReadFailure()) {
        return null;
      }
      final location =
          (result
                  as DataReadSuccess<
                    ThreadPostLocationData,
                    ThreadPostLocatorReadCapabilities
                  >)
              .data;
      final handoff = location.detailHandoff;
      if (handoff != null) {
        final handed = await _consumeHandoff(
          handoff: handoff,
          tid: tid,
          pid: pid,
          page: location.page,
        );
        if (handed case DataReadSuccess(:final data)) {
          return (data, location.page);
        }
      }
      final data = await _fetchThreadPage(tid: tid, page: location.page);
      return (data, location.page);
    } on StateError {
      return null;
    }
  }

  /// Consumes the locator handoff when the installed HTML source supports
  /// it; null means the caller must fetch the landing page normally.
  Future<DataReadResult<ThreadDetailData, ThreadDetailReadCapabilities>?>
  _consumeHandoff({
    required ThreadDetailHandoff handoff,
    required String tid,
    required String pid,
    required int page,
  }) async {
    final reader = _client.threadDetail;
    if (reader == null || reader is! ThreadDetailHandoffReader) {
      return null;
    }
    return (reader as ThreadDetailHandoffReader).consumeHandoff(
      handoff,
      tid: tid,
      pid: pid,
      page: page,
    );
  }

  // 300X pages the author view by author identity; yuri300's bounded follow-up
  // mirrors it. Match on uid first and author name as fallback so a chapter
  // whose uid failed to parse still pages through instead of truncating at
  // the first page edge.
  bool _lastPostAuthorIs(
    ThreadDetailData page, {
    required String authorId,
    required String authorName,
  }) {
    if (page.posts.isEmpty || (authorId.isEmpty && authorName.isEmpty)) {
      return false;
    }
    final ThreadPost last = page.posts.last;
    return (authorId.isNotEmpty && last.authorId.trim() == authorId) ||
        (authorName.isNotEmpty && last.author.trim() == authorName);
  }
}
