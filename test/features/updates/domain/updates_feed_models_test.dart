import 'package:flutter_test/flutter_test.dart';
import 'package:yuri300/features/updates/domain/updates_feed_models.dart';
import 'package:yamibo_forum_client/yamibo_forum_client_contracts.dart';

void main() {
  group('UpdatesFeedQuery.build', () {
    test('maps sorts onto the server filter parameters', () {
      expect(
        UpdatesFeedQuery.build(
          fid: '30',
          page: 1,
          sort: UpdatesFeedSort.newThreads,
        ).parameters,
        <String, String>{'filter': 'dateline', 'orderby': 'dateline'},
      );
      expect(
        UpdatesFeedQuery.build(
          fid: '30',
          page: 2,
          sort: UpdatesFeedSort.lastReply,
        ).parameters,
        <String, String>{'filter': 'lastpost', 'orderby': 'lastpost'},
      );
    });

    test('a type id switches the filter while keeping the ordering', () {
      final query = UpdatesFeedQuery.build(
        fid: '49',
        page: 1,
        sort: UpdatesFeedSort.lastReply,
        typeId: '121',
      );
      expect(query.fid, '49');
      expect(query.page, 1);
      expect(
        query.parameters,
        <String, String>{
          'filter': 'typeid',
          'typeid': '121',
          'orderby': 'lastpost',
        },
      );
    });

    test('maps hot and digest sorts onto their server views', () {
      expect(
        UpdatesFeedQuery.build(
          fid: '55',
          page: 1,
          sort: UpdatesFeedSort.hot,
        ).parameters,
        <String, String>{'filter': 'heat', 'orderby': 'heats'},
      );
      expect(
        UpdatesFeedQuery.build(
          fid: '55',
          page: 1,
          sort: UpdatesFeedSort.digest,
        ).parameters,
        <String, String>{'filter': 'digest', 'digest': '1'},
      );
    });

    test('a type id drops the exclusive heat/digest view parameters', () {
      expect(
        UpdatesFeedQuery.build(
          fid: '55',
          page: 1,
          sort: UpdatesFeedSort.hot,
          typeId: '34',
        ).parameters,
        <String, String>{'filter': 'typeid', 'typeid': '34'},
      );
      expect(
        UpdatesFeedQuery.build(
          fid: '55',
          page: 1,
          sort: UpdatesFeedSort.digest,
          typeId: '34',
        ).parameters,
        <String, String>{'filter': 'typeid', 'typeid': '34'},
      );
    });

    test('a server nav filter URL owns the whole query', () {
      final query = UpdatesFeedQuery.build(
        fid: '55',
        page: 3,
        sort: UpdatesFeedSort.newThreads,
        typeId: '34',
        primaryUrl:
            'forum.php?mod=forumdisplay&fid=55&filter=digest&digest=1',
      );
      expect(query.fid, '55');
      expect(query.page, 3);
      expect(query.parameters['filter'], 'digest');
      expect(query.parameters['digest'], '1');
      // The URL replaces the sort/type selection instead of merging with it.
      expect(query.parameters.containsKey('typeid'), isFalse);
      expect(query.parameters.containsKey('orderby'), isFalse);
    });
  });

  group('UpdatesFeedMerge.merge', () {
    test('sorts descending when every row has a parsed time', () {
      final a1 = _entry('a1', postedTime: DateTime(2026, 12, 1));
      final a2 = _entry('a2', postedTime: DateTime(2026, 12, 5));
      final b1 = _entry('b1', postedTime: DateTime(2026, 12, 3));
      final merged = UpdatesFeedMerge.merge([
        [a1, a2],
        [b1],
      ]);
      expect(merged.map((entry) => entry.tid), <String>['a2', 'b1', 'a1']);
    });

    test('equal times keep the original row order', () {
      final t = DateTime(2026, 12, 5);
      final merged = UpdatesFeedMerge.merge([
        [_entry('a1', postedTime: t)],
        [_entry('b1', postedTime: t)],
      ]);
      expect(merged.map((entry) => entry.tid), <String>['a1', 'b1']);
    });

    test('falls back to interleaving when a time is missing', () {
      final merged = UpdatesFeedMerge.merge([
        [_entry('a1'), _entry('a2', postedTime: DateTime(2026, 12, 9))],
        [_entry('b1'), _entry('b2')],
      ]);
      expect(merged.map((entry) => entry.tid), <String>[
        'a1',
        'b1',
        'a2',
        'b2',
      ]);
    });

    test('a single source passes through untouched', () {
      final rows = [_entry('a1'), _entry('a2')];
      expect(UpdatesFeedMerge.merge([rows, const []]), same(rows));
    });
  });

  group('UpdatesFeedSnapshot', () {
    test('withPage appends pages and dedups repeated threads', () {
      var snapshot = _snapshot();
      snapshot = snapshot.withPage(
        fid: '49',
        page: 1,
        hasMore: true,
        entries: [_entry('t1'), _entry('t2')],
      );
      snapshot = snapshot.withPage(
        fid: '49',
        page: 2,
        hasMore: false,
        entries: [_entry('t2'), _entry('t3')],
      );
      expect(snapshot.pagesByFid['49'], 2);
      expect(snapshot.hasMoreByFid['49'], isFalse);
      expect(snapshot.hasMore, isFalse);
      expect(
        snapshot.entriesByFid['49']!.map((entry) => entry.tid),
        <String>['t1', 't2', 't3'],
      );
    });

    test('hasMore stays true while any board still has pages', () {
      var snapshot = _snapshot();
      snapshot = snapshot.withPage(
        fid: '49',
        page: 1,
        hasMore: false,
        entries: [_entry('t1')],
      );
      snapshot = snapshot.withPage(
        fid: '55',
        page: 1,
        hasMore: true,
        entries: [_entry('t2')],
      );
      expect(snapshot.hasMore, isTrue);
    });

    test('entries gain parsed times from the dateline text', () {
      final entries = UpdatesFeedEntries.from(
        fid: '30',
        threads: <ForumThreadSummary>[
          ForumThreadSummary(
            tid: 't1',
            subject: 's',
            author: 'a',
            replies: 1,
            views: 2,
            dateline: '2026-7-10 16:30',
          ),
          ForumThreadSummary(
            tid: 't2',
            subject: 's',
            author: 'a',
            replies: 1,
            views: 2,
            dateline: '未知时间',
          ),
        ],
      );
      expect(entries[0].postedTime, DateTime(2026, 7, 10, 16, 30));
      expect(entries[1].postedTime, isNull);
    });

    test('board metadata carries today counters and nav filters', () {
      final snapshot = _snapshot().withBoardMetadata(
        todayPostsByFid: const <String, int>{'55': 12},
        primaryFilters: const <ForumDisplayFilterItem>[
          ForumDisplayFilterItem(label: '#热门', url: 'forum.php?filter=heat'),
        ],
      );
      expect(snapshot.todayPostsTotal, 12);
      expect(snapshot.primaryFilters, hasLength(1));
      // Selection copies keep the metadata and can carry a nav selection.
      final selected = snapshot.copyWithSelection(
        sort: UpdatesFeedSort.hot,
        typeId: null,
        primaryFilterUrl: 'forum.php?filter=heat',
      );
      expect(selected.todayPostsTotal, 12);
      expect(selected.primaryFilterUrl, 'forum.php?filter=heat');
      expect(selected.withPage(
        fid: '55',
        page: 1,
        hasMore: false,
        entries: const <UpdatesFeedEntry>[],
      ).todayPostsTotal, 12);
    });
  });
}

UpdatesFeedSnapshot _snapshot() {
  return const UpdatesFeedSnapshot(
    sort: UpdatesFeedSort.newThreads,
    typeId: null,
    pagesByFid: <String, int>{},
    hasMoreByFid: <String, bool>{},
    entriesByFid: <String, List<UpdatesFeedEntry>>{},
    typeFilters: <ForumDisplayFilterItem>[],
  );
}

UpdatesFeedEntry _entry(String tid, {DateTime? postedTime, String fid = '49'}) {
  return UpdatesFeedEntry(
    fid: fid,
    postedTime: postedTime,
    thread: ForumThreadSummary(
      tid: tid,
      subject: 'subject-$tid',
      author: 'author',
      replies: 1,
      views: 2,
      dateline: '',
    ),
  );
}
