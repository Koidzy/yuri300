import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yamibo_forum_client/yamibo_forum_client_contracts.dart';
import 'package:yuri300/core/data_source/api_result_data_read_adapter.dart';
import 'package:yuri300/core/network/api_result.dart';
import 'package:yuri300/features/forum/data/providers/forum_display_repository_providers.dart';
import 'package:yuri300/features/updates/domain/updates_feed_models.dart';
import 'package:yuri300/features/updates/presentation/updates_feed_controller.dart';

ForumThreadSummary _thread(
  String tid, {
  String subject = '更新帖子',
  String author = 'alice',
  String dateline = '',
}) {
  return ForumThreadSummary(
    tid: tid,
    subject: subject,
    author: author,
    replies: 0,
    views: 0,
    dateline: dateline,
  );
}

ForumDisplayData _display({
  required String fid,
  required List<ForumThreadSummary> threads,
  List<ForumDisplayFilterItem> typeFilters = const <ForumDisplayFilterItem>[],
  List<ForumDisplayFilterItem> primaryFilters = const <ForumDisplayFilterItem>[],
  int todayPosts = 0,
  bool? hasMore,
  int page = 1,
}) {
  return ForumDisplayData(
    fid: fid,
    forumName: '测试板块',
    currentPage: page,
    perPage: 30,
    totalThreads: threads.length,
    threads: threads,
    typeFilters: typeFilters,
    primaryFilters: primaryFilters,
    todayPosts: todayPosts,
    hasMoreOverride: hasMore,
  );
}

/// Forum display repository whose responses are completed by the test, so
/// every request can be asserted on and answered in a chosen order.
class _ScriptedForumDisplayRepository implements ForumDisplayRepository {
  final calls = <ForumDisplayQuery>[];
  final cachePolicies = <CacheLoadPolicy>[];
  final _pending = <Completer<ApiResult<ForumDisplayData>>>[];

  @override
  ForumDisplaySourceCapabilities get capabilities =>
      ForumDisplaySourceCapabilities.full;

  @override
  Future<DataReadResult<ForumDisplayData, ForumDisplayReadCapabilities>>
  getForumDisplayByQuery(
    ForumDisplayQuery query, {
    CacheLoadPolicy cachePolicy = CacheLoadPolicy.cacheFirst,
  }) async {
    calls.add(query);
    cachePolicies.add(cachePolicy);
    final completer = Completer<ApiResult<ForumDisplayData>>();
    _pending.add(completer);
    final result = await completer.future;
    return dataReadResultFromApiResult<
      ForumDisplayData,
      ForumDisplayReadCapabilities
    >(
      result,
      capabilities: ForumDisplaySourceCapabilities.full.toReadCapabilities(),
    );
  }

  void completeSuccess(int index, ForumDisplayData data) {
    _pending[index].complete(ApiSuccess<ForumDisplayData>(data));
  }

  void completeFailure(int index, String message) {
    _pending[index].complete(
      ApiFailure<ForumDisplayData>(
        ApiError(type: ApiErrorType.network, message: message),
      ),
    );
  }
}

typedef _Harness = ({
  _ScriptedForumDisplayRepository repository,
  ProviderContainer container,
  UpdatesFeedController controller,
  Future<void> built,
});

_Harness _harness(UpdatesFeedBoard board) {
  final repository = _ScriptedForumDisplayRepository();
  final container = ProviderContainer(
    overrides: [forumDisplayRepositoryProvider.overrideWithValue(repository)],
  );
  addTearDown(container.dispose);
  final subscription = container.listen(
    updatesFeedControllerProvider(board),
    (_, _) {},
  );
  addTearDown(subscription.close);
  final built = container.read(updatesFeedControllerProvider(board).future);
  final controller = container.read(
    updatesFeedControllerProvider(board).notifier,
  );
  return (
    repository: repository,
    container: container,
    controller: controller,
    built: built,
  );
}

void main() {
  test(
    'novel board fetches the light novel board and keeps its server order',
    () async {
      final h = _harness(UpdatesFeedBoard.novel);
      h.repository.completeSuccess(
        0,
        _display(
          fid: '55',
          threads: <ForumThreadSummary>[
            _thread('b', subject: '轻小说B 第1话', dateline: '2026-12-3 10:00'),
            _thread('a', subject: '轻小说A 第1话', dateline: '2026-12-2 10:00'),
          ],
          typeFilters: const <ForumDisplayFilterItem>[
            ForumDisplayFilterItem(label: '全部', url: ''),
          ],
        ),
      );
      await h.built;
      // The novel board is the single 轻小说 sub-board: one request, page 1.
      expect(h.repository.calls.map((query) => query.fid).toList(), <String>[
        '55',
      ]);
      expect(h.repository.calls.every((query) => query.page == 1), isTrue);
      expect(
        h.repository.calls.every(
          (query) => query.parameters['orderby'] == 'dateline',
        ),
        isTrue,
      );
      expect(
        h.repository.cachePolicies,
        everyElement(CacheLoadPolicy.cacheFirst),
      );
      final snapshot = h.controller.state.requireValue;
      expect(snapshot.sort, UpdatesFeedSort.newThreads);
      expect(
        snapshot.mergedEntries.map((entry) => entry.tid).toList(),
        <String>['b', 'a'],
      );
      // Type filters come from the board itself.
      expect(snapshot.typeFilters, hasLength(1));
      expect(snapshot.errorMessage, isNull);
    },
  );

  test('sort switch keeps rows visible, refetches, and returns from cache without network', () async {
    final h = _harness(UpdatesFeedBoard.novel);
    h.repository.completeSuccess(
      0,
      _display(
        fid: '55',
        threads: <ForumThreadSummary>[
          _thread('a', subject: '轻小说A 第1话', dateline: '2026-12-2 10:00'),
          // Undated thread: unknown time keeps the order stable.
          _thread('b', subject: '轻小说B 第1话'),
        ],
      ),
    );
    await h.built;
    final initial = h.controller.state.requireValue;
    expect(initial.mergedEntries.map((entry) => entry.tid).toList(), <String>[
      'a',
      'b',
    ]);

    // Tapping 最新回复: the chips switch synchronously, the loaded rows stay
    // visible, and the refetch starts right away.
    final switching = h.controller.updateSelection(
      sort: UpdatesFeedSort.lastReply,
    );
    expect(h.controller.state.requireValue.sort, UpdatesFeedSort.lastReply);
    expect(
      h.controller.state.requireValue.mergedEntries
        .map((entry) => entry.tid)
        .toList(),
      <String>['a', 'b'],
    );
    expect(h.repository.calls, hasLength(2));
    expect(h.repository.calls[1].fid, '55');
    expect(h.repository.calls[1].parameters['orderby'], 'lastpost');
    expect(h.repository.calls[1].parameters['filter'], 'lastpost');
    h.repository.completeSuccess(
      1,
      _display(
        fid: '55',
        threads: <ForumThreadSummary>[
          _thread('c', subject: '新回复条目', dateline: '2026-12-4 10:00'),
        ],
      ),
    );
    await switching;
    final sorted = h.controller.state.requireValue;
    expect(sorted.sort, UpdatesFeedSort.lastReply);
    expect(
      sorted.mergedEntries.map((entry) => entry.tid).toList(),
      contains('c'),
    );

    // Switching back to 最新发布 is a pure memory hit: no new requests and
    // the very same snapshot object.
    await h.controller.updateSelection(sort: UpdatesFeedSort.newThreads);
    expect(h.repository.calls, hasLength(2));
    expect(identical(h.controller.state.requireValue, initial), isTrue);
    expect(h.controller.state.requireValue.sort, UpdatesFeedSort.newThreads);
  });

  test(
    'type filter refetches with typeid and clearing it reuses the cached feed',
    () async {
      final h = _harness(UpdatesFeedBoard.novel);
      h.repository.completeSuccess(
        0,
        _display(
          fid: '55',
          threads: <ForumThreadSummary>[
            _thread('a', subject: '轻小说A 第1话', dateline: '2026-12-2 10:00'),
          ],
        ),
      );
      await h.built;
      final initial = h.controller.state.requireValue;

      final filtering = h.controller.updateSelection(typeId: '147');
      expect(h.repository.calls, hasLength(2));
      expect(h.repository.calls[1].fid, '55');
      expect(h.repository.calls[1].parameters['filter'], 'typeid');
      expect(h.repository.calls[1].parameters['typeid'], '147');
      h.repository.completeSuccess(
        1,
        _display(
          fid: '55',
          threads: <ForumThreadSummary>[_thread('t1', subject: '公告类条目')],
        ),
      );
      await filtering;
      expect(h.controller.state.requireValue.typeId, '147');
      expect(
        h.controller.state.requireValue.mergedEntries
          .map((entry) => entry.tid)
          .toList(),
        <String>['t1'],
      );

      // Clearing the filter returns to the cached initial feed without a fetch.
      await h.controller.updateSelection(typeId: '');
      expect(h.repository.calls, hasLength(2));
      expect(identical(h.controller.state.requireValue, initial), isTrue);
      expect(h.controller.state.requireValue.typeId, isNull);
    },
  );

  test('re-selecting the current sort does not touch the network', () async {
    final h = _harness(UpdatesFeedBoard.novel);
    h.repository.completeSuccess(
      0,
      _display(fid: '55', threads: const <ForumThreadSummary>[]),
    );
    await h.built;
    await h.controller.updateSelection(sort: UpdatesFeedSort.newThreads);
    expect(h.repository.calls, hasLength(1));
  });

  test('loadMore refetches the board when it reports more rows and de-duplicates threads', () async {
    final h = _harness(UpdatesFeedBoard.novel);
    h.repository.completeSuccess(
      0,
      _display(
        fid: '55',
        threads: <ForumThreadSummary>[
          _thread('a', subject: '轻小说A 第1话', dateline: '2026-12-2 10:00'),
        ],
        hasMore: true,
      ),
    );
    await h.built;
    expect(h.controller.state.requireValue.hasMore, isTrue);

    final loading = h.controller.loadMore();
    expect(h.repository.calls, hasLength(2));
    expect(h.repository.calls[1].fid, '55');
    expect(h.repository.calls[1].page, 2);
    h.repository.completeSuccess(
      1,
      _display(
        fid: '55',
        threads: <ForumThreadSummary>[
          _thread('a', subject: '轻小说A 第1话', dateline: '2026-12-2 10:00'),
          _thread('z', subject: '轻小说A 第2话', dateline: '2026-12-1 10:00'),
        ],
        page: 2,
        hasMore: false,
      ),
    );
    await loading;
    final snapshot = h.controller.state.requireValue;
    expect(
      snapshot.entriesByFid['55']!.map((entry) => entry.tid).toList(),
      <String>['a', 'z'],
    );
    expect(snapshot.hasMore, isFalse);

    // No next page left: loadMore is a no-op.
    await h.controller.loadMore();
    expect(h.repository.calls, hasLength(2));
  });

  test(
    'a failing fetch reports an error while the snapshot stays empty',
    () async {
      final h = _harness(UpdatesFeedBoard.novel);
      h.repository.completeFailure(0, 'boom');
      await h.built;
      final snapshot = h.controller.state.requireValue;
      expect(snapshot.errorMessage, contains('boom'));
      expect(snapshot.mergedEntries, isEmpty);
    },
  );

  test(
    'today counters and server nav filters ride along with the board load',
    () async {
      final h = _harness(UpdatesFeedBoard.novel);
      h.repository.completeSuccess(
        0,
        _display(
          fid: '55',
          threads: <ForumThreadSummary>[_thread('a')],
          todayPosts: 7,
          primaryFilters: const <ForumDisplayFilterItem>[
            ForumDisplayFilterItem(
              label: '#精華',
              url: 'forum.php?mod=forumdisplay&fid=55&filter=digest&digest=1',
            ),
          ],
          hasMore: false,
        ),
      );
      await h.built;
      final snapshot = h.controller.state.requireValue;
      expect(snapshot.todayPostsTotal, 7);
      expect(snapshot.primaryFilters, hasLength(1));
      expect(snapshot.errorMessage, isNull);
    },
  );

  test(
    'a server nav filter selection loads the parsed URL query and a sort '
    'tap clears it',
    () async {
      const digestUrl =
          'forum.php?mod=forumdisplay&fid=55&filter=digest&digest=1';
      final h = _harness(UpdatesFeedBoard.novel);
      h.repository.completeSuccess(
        0,
        _display(
          fid: '55',
          threads: <ForumThreadSummary>[_thread('a')],
          todayPosts: 7,
          primaryFilters: const <ForumDisplayFilterItem>[
            ForumDisplayFilterItem(label: '#精華', url: digestUrl),
          ],
          hasMore: false,
        ),
      );
      await h.built;

      // Tapping the nav chip replaces the whole query with the parsed URL.
      final filtering = h.controller.updateSelection(primaryUrl: digestUrl);
      expect(h.repository.calls, hasLength(2));
      expect(h.repository.calls[1].fid, '55');
      expect(h.repository.calls[1].parameters['filter'], 'digest');
      expect(h.repository.calls[1].parameters['digest'], '1');
      h.repository.completeSuccess(
        1,
        _display(
          fid: '55',
          threads: <ForumThreadSummary>[_thread('d')],
          todayPosts: 7,
          primaryFilters: const <ForumDisplayFilterItem>[
            ForumDisplayFilterItem(label: '#精華', url: digestUrl),
          ],
          hasMore: false,
        ),
      );
      await filtering;
      expect(h.controller.state.requireValue.primaryFilterUrl, digestUrl);

      // Tapping a sort button clears the nav filter and returns to the
      // sort-driven query; board metadata survives the switch.
      final reswitching = h.controller.updateSelection(
        sort: UpdatesFeedSort.hot,
        primaryUrl: '',
      );
      expect(h.repository.calls, hasLength(3));
      expect(h.repository.calls[2].parameters['filter'], 'heat');
      expect(h.repository.calls[2].parameters['orderby'], 'heats');
      h.repository.completeSuccess(
        2,
        _display(
          fid: '55',
          threads: <ForumThreadSummary>[_thread('h')],
          todayPosts: 7,
          primaryFilters: const <ForumDisplayFilterItem>[
            ForumDisplayFilterItem(label: '#精華', url: digestUrl),
          ],
          hasMore: false,
        ),
      );
      await reswitching;
      final switched = h.controller.state.requireValue;
      expect(switched.sort, UpdatesFeedSort.hot);
      expect(switched.primaryFilterUrl, isNull);
      expect(switched.todayPostsTotal, 7);
      expect(switched.primaryFilters, hasLength(1));
    },
  );
}
