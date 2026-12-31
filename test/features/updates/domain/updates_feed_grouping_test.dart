import 'package:flutter_test/flutter_test.dart';
import 'package:yamibo_forum_client/yamibo_forum_client_contracts.dart';
import 'package:yuri300/features/updates/domain/updates_feed_grouping.dart';
import 'package:yuri300/features/updates/domain/updates_feed_models.dart';
import 'package:yuri300/features/updates/domain/updates_thread_time_parser.dart';

/// Builds one feed entry with its parsed post time (null when [dateline] is
/// unparseable), mirroring what the controller stores after a board read.
UpdatesFeedEntry _entry(
  String tid, {
  required String fid,
  String subject = '更新帖子',
  String author = 'alice',
  String dateline = '',
}) {
  return UpdatesFeedEntry(
    fid: fid,
    thread: ForumThreadSummary(
      tid: tid,
      subject: subject,
      author: author,
      replies: 0,
      views: 0,
      dateline: dateline,
    ),
    postedTime: const UpdatesThreadTimeParser().parse(dateline),
  );
}

void main() {
  group('UpdatesFeedGrouper comic rows', () {
    test('merges chapter threads of one work ordered by chapter number', () {
      final items = UpdatesFeedGrouper.group(
        board: UpdatesFeedBoard.comic,
        entries: <UpdatesFeedEntry>[
          // Feed order is newest first; chapter order must win inside the row.
          _entry(
            't2',
            fid: '30',
            subject: '【测试汉化组】[测试作者]作品甲 第2话',
            dateline: '2026-12-2 10:00',
          ),
          _entry(
            't1',
            fid: '30',
            subject: '【测试汉化组】[测试作者]作品甲 第1话',
            dateline: '2026-12-1 10:00',
          ),
        ],
      );
      expect(items, hasLength(1));
      expect(items.single, isA<UpdatesWorkFeedItem>());
      final work = items.single as UpdatesWorkFeedItem;
      expect(work.title, '作品甲');
      expect(
        work.chapters.map((chapter) => chapter.entry.tid).toList(),
        <String>['t1', 't2'],
      );
      expect(work.chapters.map((chapter) => chapter.label).toList(), <String>[
        '第1话',
        '第2话',
      ]);
    });

    test('comic threads without a chapter marker stay on their own rows', () {
      final items = UpdatesFeedGrouper.group(
        board: UpdatesFeedBoard.comic,
        entries: <UpdatesFeedEntry>[
          _entry(
            'c1',
            fid: '30',
            subject: '【测试汉化组】[测试作者]无章节漫画',
            dateline: '2026-12-1 10:00',
          ),
          _entry(
            'c2',
            fid: '30',
            subject: '【测试汉化组】[测试作者]无章节漫画',
            dateline: '2026-12-2 10:00',
          ),
        ],
      );
      expect(items, hasLength(2));
      expect(items.every((item) => item is UpdatesSingleFeedItem), isTrue);
    });

    test('a work with only one loaded chapter stays on its own row', () {
      final items = UpdatesFeedGrouper.group(
        board: UpdatesFeedBoard.comic,
        entries: <UpdatesFeedEntry>[
          _entry(
            'solo',
            fid: '30',
            subject: '【测试汉化组】[测试作者]独作 第1话',
            dateline: '2026-12-1 10:00',
          ),
          _entry(
            'other',
            fid: '30',
            subject: '【测试汉化组】[测试作者]另作 第1话',
            dateline: '2026-12-2 10:00',
          ),
        ],
      );
      expect(items, hasLength(2));
      expect(items.every((item) => item is UpdatesSingleFeedItem), isTrue);
    });

    test('orders merged rows by newest activity when all times are known', () {
      final items = UpdatesFeedGrouper.group(
        board: UpdatesFeedBoard.comic,
        entries: <UpdatesFeedEntry>[
          _entry(
            'old',
            fid: '30',
            subject: '【测试汉化组】[测试作者]旧作 第1话',
            dateline: '2026-12-1 10:00',
          ),
          _entry(
            'new',
            fid: '30',
            subject: '【测试汉化组】[测试作者]新作 第1话',
            dateline: '2026-12-5 10:00',
          ),
        ],
      );
      expect(items.map((item) => item.entries.single.tid).toList(), <String>[
        'new',
        'old',
      ]);
    });

    test('keeps feed order when a row time is unknown', () {
      final items = UpdatesFeedGrouper.group(
        board: UpdatesFeedBoard.comic,
        entries: <UpdatesFeedEntry>[
          _entry('a', fid: '30', subject: '【测试汉化组】[测试作者]作品甲 第1话'),
          _entry(
            'b',
            fid: '30',
            subject: '【测试汉化组】[测试作者]作品乙 第1话',
            dateline: '2026-12-5 10:00',
          ),
        ],
      );
      expect(items.map((item) => item.entries.single.tid).toList(), <String>[
        'a',
        'b',
      ]);
    });
  });

  group('UpdatesFeedGrouper novel rows', () {
    test('merges same title+author threads newest first, other authors stay single', () {
      final items = UpdatesFeedGrouper.group(
        board: UpdatesFeedBoard.novel,
        entries: <UpdatesFeedEntry>[
          _entry(
            'n1',
            fid: '49',
            subject: '【转载】测试小说',
            author: 'alice',
            dateline: '2026-12-1 10:00',
          ),
          _entry(
            'n2',
            fid: '49',
            subject: '【转载】测试小说',
            author: 'alice',
            dateline: '2026-12-3 10:00',
          ),
          _entry(
            'n3',
            fid: '55',
            subject: '【转载】测试小说',
            author: 'bob',
            dateline: '2026-12-2 10:00',
          ),
        ],
      );
      expect(items, hasLength(2));
      // Row order follows newest activity: the merged work (12-3) comes
      // before the other-author single (12-2).
      expect(items.first, isA<UpdatesWorkFeedItem>());
      final work = items.first as UpdatesWorkFeedItem;
      expect(work.title, '测试小说');
      expect(
        work.chapters.map((chapter) => chapter.entry.tid).toList(),
        <String>['n2', 'n1'],
      );
      expect(items.last, isA<UpdatesSingleFeedItem>());
      expect((items.last as UpdatesSingleFeedItem).entry.tid, 'n3');
    });
  });

  group('UpdatesFeedGrouper edges', () {
    test('fewer than two entries are never grouped', () {
      expect(
        UpdatesFeedGrouper.group(
          board: UpdatesFeedBoard.comic,
          entries: const <UpdatesFeedEntry>[],
        ),
        isEmpty,
      );
      final items = UpdatesFeedGrouper.group(
        board: UpdatesFeedBoard.novel,
        entries: <UpdatesFeedEntry>[
          _entry(
            'n1',
            fid: '49',
            subject: '【转载】测试小说',
            dateline: '2026-12-1 10:00',
          ),
        ],
      );
      expect(items, hasLength(1));
      expect(items.single, isA<UpdatesSingleFeedItem>());
    });
  });
}
