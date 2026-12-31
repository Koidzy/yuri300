import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:yamibo_forum_client/yamibo_forum_client_contracts.dart';
import 'package:yuri300/core/network/yamibo_forum_client_provider.dart';
import 'package:yuri300/features/novel/data/x300_pipeline/x300_novel_episode_composer.dart';
import 'package:yuri300/features/novel/domain/models/novel_chapter_sync_models.dart';
import 'package:yuri300/features/novel/domain/models/novel_thread_models.dart';

final class PackageNovelThreadGateway implements NovelThreadGateway {
  PackageNovelThreadGateway({ThreadRepository? threadDetail})
    : _threadDetail = threadDetail;

  /// Mobile viewthread HTML source — the sole 300X reading path.
  ///
  /// The forum client installs ThreadDetailHtmlRepository here
  /// (forum_client_builder.dart createHtmlThreadDetail); it fetches
  /// `forum.php?mod=viewthread&mobile=2` with the session cookies — the same
  /// endpoint proven by 300X, which renders threads whose author-filtered API
  /// payload is a permission stub (readperm-restricted threads).
  final ThreadRepository? _threadDetail;

  /// Defensive cap for the HTML scan. Author chapters are served in dense
  /// pages (200 by default), so a novel thread rarely needs more HTML pages
  /// than this. Reaching the cap ends the scan as if exhausted so pagination
  /// still terminates honestly.
  static const int _maxHtmlThreadPages = 60;

  /// 单线程缓存：只保留当前正在流式读取的线程扫描状态。旧实现把整条
  /// 线程的所有楼层（最多 60 页原文）长期缓存在内存里，解析长小说时
  /// 原生堆动辄数百 MB，是 OOM 的直接诱因之一。已下发的作者楼会立即
  /// 从待发队列移除，内存峰值被压到“一页楼层”的量级。
  final Map<String, _LazyAuthorScan> _authorScans = {};

  @override
  Future<ThreadDetailData> loadAuthorPostsPage({
    required String tid,
    required String authorId,
    required int page,
    int postsPerPage = 200,
  }) async {
    final normalizedAuthorId = authorId.trim();
    final threadDetail = _threadDetail;
    if (threadDetail == null || normalizedAuthorId.isEmpty) {
      throw NovelChapterSyncException(
        NovelChapterSyncFailureCode.threadBlocked,
        detail: '300X mobile viewthread could not read thread $tid.',
      );
    }
    final key = '$tid|$normalizedAuthorId';
    var scan = _authorScans[key];
    if (scan == null) {
      _authorScans.clear();
      scan = _LazyAuthorScan(
        threadDetail: threadDetail,
        tid: tid,
        authorId: normalizedAuthorId,
      );
      _authorScans[key] = scan;
    }
    final ThreadDetailData? result;
    try {
      result = await scan.takePage(page: page, postsPerPage: postsPerPage);
    } catch (_) {
      _authorScans.remove(key);
      throw NovelChapterSyncException(
        NovelChapterSyncFailureCode.threadBlocked,
        detail: '300X mobile viewthread could not read thread $tid.',
      );
    }
    if (result == null) {
      _authorScans.remove(key);
      throw NovelChapterSyncException(
        NovelChapterSyncFailureCode.threadBlocked,
        detail: '300X mobile viewthread could not read thread $tid.',
      );
    }
    return result;
  }
}

/// 懒加载、按页流式产出作者楼层的扫描器。
///
/// 旧实现每次 `loadAuthorPostsPage` 都先把整条线程 60 页全部抓完并常驻
/// 内存，再切页返回；长篇小说光“列出目录”就要扫完整栋楼，耗时且吃内存。
/// 现在只在需要填满当前一页作者楼时才继续抓取后续线程页（4 页一组并行），
/// 已返回的楼层立即丢弃，页面元信息与未消费的少量作者楼留在扫描状态里。
final class _LazyAuthorScan {
  _LazyAuthorScan({
    required this.threadDetail,
    required this.tid,
    required this.authorId,
  });

  final ThreadRepository threadDetail;
  final String tid;
  final String authorId;

  static const int _prefetchWindow = 4;

  final List<ThreadPost> _pending = <ThreadPost>[];
  int _nextThreadPage = 1;
  int _served = 0;
  int _consecutiveFailures = 0;
  bool _ended = false;
  bool _systemicFailure = false;
  bool _hasMeta = false;
  int? _estimatedTotalPages;

  String _fid = '';
  String _subject = '';
  String _threadAuthor = '';
  String _matchedAuthorName = '';
  int _replies = 0;
  int _views = 0;

  Future<ThreadDetailData?> takePage({
    required int page,
    required int postsPerPage,
  }) async {
    if (page < 1 || postsPerPage < 1) {
      return null;
    }
    final int start = (page - 1) * postsPerPage;
    if (start != _served) {
      // 仅支持顺序翻页（同步服务就是顺序 1..N）。已结束且请求的是更靠后的
      // 空尾页时，诚实返回空页。
      if (_ended && start >= _served + _pending.length) {
        return _emptyPage(page, postsPerPage);
      }
      return null;
    }

    // 多取 1 条用于判断 hasMore；不满足且未结束就继续向后抓线程页。
    while (!_ended && _pending.length <= postsPerPage) {
      await _fetchNextWindow();
    }
    if (!_hasMeta && _systemicFailure) {
      return null;
    }
    final bool hasMore = !_ended || _pending.length > postsPerPage;
    final int count = _pending.length < postsPerPage
        ? _pending.length
        : postsPerPage;
    final List<ThreadPost> posts = _pending.sublist(0, count);
    _pending.removeRange(0, count);
    _served += count;
    return ThreadDetailData(
      tid: tid,
      fid: _fid,
      subject: _subject,
      author: _threadAuthor,
      replies: _replies,
      views: _views,
      currentPage: page,
      perPage: postsPerPage,
      posts: posts,
      hasMoreOverride: hasMore,
      nextPageUrl: hasMore ? 'author-page:${page + 1}' : null,
    );
  }

  ThreadDetailData _emptyPage(int page, int postsPerPage) {
    return ThreadDetailData(
      tid: tid,
      fid: _fid,
      subject: _subject,
      author: _threadAuthor,
      replies: _replies,
      views: _views,
      currentPage: page,
      perPage: postsPerPage,
      posts: const <ThreadPost>[],
      hasMoreOverride: false,
    );
  }

  Future<void> _fetchNextWindow() async {
    if (_systemicFailure || _ended) {
      return;
    }
    if (_nextThreadPage > PackageNovelThreadGateway._maxHtmlThreadPages) {
      _ended = true;
      return;
    }
    final int windowStart = _nextThreadPage;
    int windowEnd;
    final int? estimate = _estimatedTotalPages;
    if (estimate == null || windowStart > estimate) {
      // 不知道总页数（或已超过按回复数估算的页数）时逐页探测，避免对
      // 不存在的页发起无意义请求。
      windowEnd = windowStart;
    } else {
      final int remaining = estimate - windowStart + 1;
      final int span = remaining < _prefetchWindow
          ? remaining
          : _prefetchWindow;
      windowEnd = windowStart + span - 1;
    }
    if (windowEnd > PackageNovelThreadGateway._maxHtmlThreadPages) {
      windowEnd = PackageNovelThreadGateway._maxHtmlThreadPages;
    }
    _nextThreadPage = windowEnd + 1;

    final Map<int, Future<DataReadResult<
      ThreadDetailData,
      ThreadDetailReadCapabilities
    >?>> futures = <int, Future<DataReadResult<
      ThreadDetailData,
      ThreadDetailReadCapabilities
    >?>>{};
    for (int p = windowStart; p <= windowEnd; p++) {
      futures[p] = threadDetail
          .getThreadDetail(tid: tid, page: p)
          .then<DataReadResult<ThreadDetailData, ThreadDetailReadCapabilities>?>(
            (r) => r,
            onError: (Object _) => null,
          );
    }

    for (int p = windowStart; p <= windowEnd; p++) {
      final result = await futures[p];
      if (result == null || result is DataReadFailure) {
        _consecutiveFailures++;
        if (_consecutiveFailures >= 3) {
          _systemicFailure = true;
          _ended = true;
          break;
        }
        continue;
      }
      _consecutiveFailures = 0;
      final ThreadDetailData detail =
          (result
                  as DataReadSuccess<
                    ThreadDetailData,
                    ThreadDetailReadCapabilities
                  >)
              .data;
      if (!_hasMeta) {
        _hasMeta = true;
        _fid = detail.fid;
        _subject = detail.subject;
        _threadAuthor = detail.author;
        _replies = detail.replies;
        _views = detail.views;
      }
      final int pagePosts = detail.perPage > 0
          ? detail.perPage
          : detail.posts.length;
      if (_estimatedTotalPages == null &&
          detail.replies > 0 &&
          pagePosts > 0) {
        _estimatedTotalPages = ((detail.replies + 1) / pagePosts).ceil();
      }
      for (final post in detail.posts) {
        final String postAuthorId = post.authorId.trim();
        final String postAuthorName = post.author.trim();
        final bool matchesAuthor =
            postAuthorId == authorId ||
            (_matchedAuthorName.isNotEmpty &&
                postAuthorName == _matchedAuthorName) ||
            // 合作译者/不同账号发布的章节楼也纳入，避免多作者作品整卷丢失；
            // 需有明确章节标题且篇幅足够，普通读者回复不会命中。
            X300NovelEpisodeComposer.looksLikeStrongChapterPost(post);
        if (matchesAuthor) {
          if (_matchedAuthorName.isEmpty) {
            _matchedAuthorName = postAuthorName;
          }
          _pending.add(post);
        }
      }
      if (!detail.hasMore) {
        _ended = true;
        break;
      }
    }
  }
}

final novelThreadGatewayProvider = Provider<NovelThreadGateway>((ref) {
  final client = ref.watch(yamiboForumClientProvider);
  return PackageNovelThreadGateway(threadDetail: client.threadDetail);
});