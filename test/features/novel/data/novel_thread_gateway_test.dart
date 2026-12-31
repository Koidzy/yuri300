import 'package:flutter_test/flutter_test.dart';
import 'package:yamibo_forum_client/yamibo_forum_client_contracts.dart';
import 'package:yuri300/features/novel/data/services/novel_thread_gateway.dart';
import 'package:yuri300/features/novel/domain/models/novel_chapter_sync_models.dart';

void main() {
  group('PackageNovelThreadGateway', () {
    test(
      'serves the requested author posts from the mobile HTML viewthread',
      () async {
        final threadDetail = _FakeThreadRepository({
          1: _threadPage(
            posts: [
              _post('5001', '1'),
              _post('5002', '9'),
              _post('5003', '1'),
              _post('5004', '1'),
              _post('5005', '9'),
            ],
            hasMore: false,
          ),
        });
        final gateway = PackageNovelThreadGateway(threadDetail: threadDetail);

        final result = await gateway.loadAuthorPostsPage(
          tid: '200',
          authorId: '1',
          page: 1,
        );

        expect(threadDetail.requestedPages, [1]);
        expect(result.tid, '200');
        expect(result.subject, '小说标题');
        expect(result.currentPage, 1);
        // Only the requested author's posts survive the scan filter.
        expect(result.posts.map((post) => post.pid), ['5001', '5003', '5004']);
        expect(result.hasMore, isFalse);
        expect(result.nextPageUrl, isNull);
      },
    );

    test(
      'serves later pages from the cached scan and stops honestly',
      () async {
        final threadDetail = _FakeThreadRepository({
          1: _threadPage(
            posts: [for (var i = 0; i < 150; i++) _post('p${1000 + i}', '1')],
            hasMore: true,
          ),
          2: _threadPage(
            posts: [for (var i = 0; i < 100; i++) _post('p${2000 + i}', '1')],
            hasMore: false,
          ),
        });
        final gateway = PackageNovelThreadGateway(threadDetail: threadDetail);

        final first = await gateway.loadAuthorPostsPage(
          tid: '200',
          authorId: '1',
          page: 1,
        );
        final second = await gateway.loadAuthorPostsPage(
          tid: '200',
          authorId: '1',
          page: 2,
        );

        // One cached scan serves both pages; no HTML re-fetch on page 2.
        expect(threadDetail.requestedPages, [1, 2]);
        expect(first.posts.length, 200);
        expect(first.currentPage, 1);
        expect(first.hasMore, isTrue);
        expect(first.nextPageUrl, 'author-page:2');
        expect(second.posts.length, 50);
        expect(second.currentPage, 2);
        expect(second.hasMore, isFalse);
        expect(second.nextPageUrl, isNull);
      },
    );

    test(
      'throws a classified threadBlocked error when no HTML source is '
      'installed',
      () async {
        final gateway = PackageNovelThreadGateway();

        expect(
          () =>
              gateway.loadAuthorPostsPage(tid: '200', authorId: '1', page: 1),
          throwsA(
            isA<NovelChapterSyncException>().having(
              (error) => error.code,
              'code',
              NovelChapterSyncFailureCode.threadBlocked,
            ),
          ),
        );
      },
    );

    test(
      'throws a classified threadBlocked error when the HTML scan fails',
      () async {
        // The scan skips a single failed page but aborts after 3 consecutive
        // failures, so every probed page must fail for the scan to give up.
        final threadDetail = _FakeThreadRepository({
          for (var page = 1; page <= 3; page++)
            page: const DataReadFailure(
              kind: DataReadFailureKind.business,
              code: 'thread_detail_posts_missing',
              diagnosticMessage: 'HTML 也读不到',
            ),
        });
        final gateway = PackageNovelThreadGateway(threadDetail: threadDetail);

        // The scan aborts honestly: a classified threadBlocked error surfaces
        // instead of a partial set.
        expect(
          () =>
              gateway.loadAuthorPostsPage(tid: '200', authorId: '1', page: 1),
          throwsA(
            isA<NovelChapterSyncException>()
                .having(
                  (error) => error.code,
                  'code',
                  NovelChapterSyncFailureCode.threadBlocked,
                )
                .having(
                  (error) => error.detail,
                  'detail',
                  '300X mobile viewthread could not read thread 200.',
                ),
          ),
        );
      },
    );

    test(
      'serves the collected prefix when the page cap is reached with more '
      'pages left',
      () async {
        // Every page reports hasMore, so the scan runs into the defensive
        // page cap. Partial chapters beat zero: the collected prefix is
        // served (and cached) instead of refusing the whole scan; the sync
        // service's promote logic only deletes chapters it has seen, so the
        // remaining pages are picked up by the next incremental sync.
        final threadDetail = _FakeThreadRepository({
          for (var page = 1; page <= 80; page++)
            page: _threadPage(posts: [_post('$page', '1')], hasMore: true),
        });
        final gateway = PackageNovelThreadGateway(threadDetail: threadDetail);

        final result = await gateway.loadAuthorPostsPage(
          tid: '200',
          authorId: '1',
          page: 1,
        );

        // The scan walked the full page cap before giving up.
        expect(threadDetail.requestedPages.length, 60);
        // One post per page across 60 pages: the collected prefix fits in a
        // single 200-post page and is served whole, honestly exhausted.
        expect(result.posts.length, 60);
        expect(result.currentPage, 1);
        expect(result.hasMore, isFalse);
        expect(result.nextPageUrl, isNull);
      },
    );
  });
}

final class _FakeThreadRepository implements ThreadRepository {
  _FakeThreadRepository(this.pages);

  final Map<
    int,
    DataReadResult<ThreadDetailData, ThreadDetailReadCapabilities>
  >
  pages;
  final requestedTids = <String>[];
  final requestedPages = <int>[];

  @override
  ThreadDetailSourceCapabilities get capabilities =>
      ThreadDetailSourceCapabilities.full;

  @override
  Future<
    DataReadResult<ThreadDetailData, ThreadDetailReadCapabilities>
  >
  getThreadDetail({
    required String tid,
    int page = 1,
    ThreadDetailQuery query = const ThreadDetailQuery(),
  }) async {
    requestedTids.add(tid);
    requestedPages.add(page);
    return pages[page]!;
  }
}

DataReadResult<ThreadDetailData, ThreadDetailReadCapabilities> _threadPage({
  required List<ThreadPost> posts,
  required bool hasMore,
}) {
  return DataReadSuccess(
    data: ThreadDetailData(
      tid: '200',
      fid: '7',
      subject: '小说标题',
      author: '楼主A',
      replies: 100,
      views: 0,
      currentPage: 1,
      perPage: posts.length,
      posts: posts,
      hasMoreOverride: hasMore,
    ),
    capabilities: ThreadDetailSourceCapabilities.full.toReadCapabilities(),
    metadata: const DataReadMetadata.network(),
  );
}

ThreadPost _post(String pid, String authorId) => ThreadPost(
  pid: pid,
  author: '用户$authorId',
  authorId: authorId,
  message: '<p>$pid</p>',
  number: 1,
  isFirst: false,
  dateline: '2026-01-01',
);