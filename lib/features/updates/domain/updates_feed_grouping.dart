import 'package:content_title_core/content_title_core.dart';

import 'updates_feed_models.dart';

/// One row of the grouped update feed: either a single thread or a merged
/// work whose chapter/episode threads are sorted inside the row.
sealed class UpdatesFeedItem {
  const UpdatesFeedItem();

  /// Newest activity among the entries of this row; null when unknown.
  DateTime? get latestTime;

  /// The threads this row can open, in display order.
  List<UpdatesFeedEntry> get entries;
}

/// A thread that stays on its own row (no work partner was loaded, or its
/// title carries no chapter marker to group by).
final class UpdatesSingleFeedItem extends UpdatesFeedItem {
  const UpdatesSingleFeedItem(this.entry);

  final UpdatesFeedEntry entry;

  @override
  DateTime? get latestTime => entry.postedTime;

  @override
  List<UpdatesFeedEntry> get entries => <UpdatesFeedEntry>[entry];
}

/// One chapter/episode row inside a merged work.
final class UpdatesFeedChapter {
  const UpdatesFeedChapter({required this.entry, this.label});

  final UpdatesFeedEntry entry;

  /// Chapter/episode label parsed from the thread title (for example
  /// `第3话`); null when the parser found none, in which case the page falls
  /// back to the raw subject.
  final String? label;
}

/// Threads of one work merged the way the 300X updated section grouped them.
final class UpdatesWorkFeedItem extends UpdatesFeedItem {
  const UpdatesWorkFeedItem({required this.title, required this.chapters});

  /// Work name shared by the merged threads.
  final String title;

  /// Chapters in display order.
  final List<UpdatesFeedChapter> chapters;

  @override
  DateTime? get latestTime {
    DateTime? latest;
    for (final chapter in chapters) {
      final entry = chapter.entry;
      final time = entry.postedTime;
      if (time != null && (latest == null || time.isAfter(latest))) {
        latest = time;
      }
    }
    return latest;
  }

  @override
  List<UpdatesFeedEntry> get entries =>
      chapters.map((chapter) => chapter.entry).toList(growable: false);
}

/// Groups loaded update entries the way 300X merged its updated section:
/// threads carrying a chapter marker belong to the work named by their
/// cleaned title, and a work only collapses into one row when at least two
/// of its threads are loaded. Everything else stays a single row, and the
/// merged feed keeps its recency order (or the feed's own order when the
/// row times are not trustworthy).
abstract final class UpdatesFeedGrouper {
  static const ComicTitleAnalyzer _comicAnalyzer = PetitComicTitleAnalyzer();
  static const NovelTitleSanitizer _novelSanitizer =
      DefaultNovelTitleSanitizer();

  static List<UpdatesFeedItem> group({
    required UpdatesFeedBoard board,
    required List<UpdatesFeedEntry> entries,
  }) {
    if (entries.length < 2) {
      return [for (final entry in entries) UpdatesSingleFeedItem(entry)];
    }
    final items = <UpdatesFeedItem>[];
    final firstIndex = <UpdatesFeedItem, int>{};
    if (board == UpdatesFeedBoard.comic) {
      _groupComic(entries, items, firstIndex);
    } else {
      _groupNovel(entries, items, firstIndex);
    }
    return _orderByRecency(items, firstIndex, entries);
  }

  /// Comic threads: the title parser splits `作品名 第N话` into a book name
  /// and a chapter marker; threads of one book merge into a single row.
  static void _groupComic(
    List<UpdatesFeedEntry> entries,
    List<UpdatesFeedItem> items,
    Map<UpdatesFeedItem, int> firstIndex,
  ) {
    final chaptersByKey = <String, List<_ComicChapter>>{};
    for (var index = 0; index < entries.length; index++) {
      final entry = entries[index];
      final analysis = _comicAnalyzer.analyze(entry.subject);
      final hasChapterMarker =
          analysis.episodeLabel != null || analysis.chapterNumber != null;
      final key = analysis.cleanBookName.trim().toLowerCase();
      if (!hasChapterMarker || key.isEmpty) {
        // No chapter marker (or the title is only a marker): no work to
        // group by, so the thread keeps its own row.
        final item = UpdatesSingleFeedItem(entry);
        firstIndex[item] = index;
        items.add(item);
        continue;
      }
      (chaptersByKey[key] ??= <_ComicChapter>[]).add(
        _ComicChapter(
          entry: entry,
          index: index,
          label: analysis.episodeLabel,
          chapterNumber: analysis.chapterNumber,
          bookName: analysis.cleanBookName.trim(),
        ),
      );
    }
    for (final chapters in chaptersByKey.values) {
      if (chapters.length < 2) {
        final single = UpdatesSingleFeedItem(chapters.single.entry);
        firstIndex[single] = chapters.single.index;
        items.add(single);
        continue;
      }
      chapters.sort(_compareComicChapters);
      final item = UpdatesWorkFeedItem(
        title: chapters.first.bookName,
        chapters: [
          for (final chapter in chapters)
            UpdatesFeedChapter(entry: chapter.entry, label: chapter.label),
        ],
      );
      firstIndex[item] = chapters
          .map((chapter) => chapter.index)
          .reduce((left, right) => left < right ? left : right);
      items.add(item);
    }
  }

  static int _compareComicChapters(_ComicChapter left, _ComicChapter right) {
    final leftNumber = left.chapterNumber;
    final rightNumber = right.chapterNumber;
    if (leftNumber != null || rightNumber != null) {
      if (leftNumber == null) return 1;
      if (rightNumber == null) return -1;
      if (leftNumber != rightNumber) return leftNumber.compareTo(rightNumber);
    }
    // Same chapter (or none parsed): newest activity first, tid as the
    // deterministic last tiebreak.
    final byTime = _compareTimesDesc(
      left.entry.postedTime,
      right.entry.postedTime,
    );
    if (byTime != 0) return byTime;
    return left.entry.tid.compareTo(right.entry.tid);
  }

  /// Novel threads: every thread is a work post, so rows merge only when the
  /// sanitized title and the author both match (a repost or a multi-part
  /// series of the same work).
  static void _groupNovel(
    List<UpdatesFeedEntry> entries,
    List<UpdatesFeedItem> items,
    Map<UpdatesFeedItem, int> firstIndex,
  ) {
    final rowsByKey = <String, List<_NovelRow>>{};
    for (var index = 0; index < entries.length; index++) {
      final entry = entries[index];
      final title = _novelSanitizer.sanitize(entry.subject).trim();
      if (title.isEmpty) {
        final item = UpdatesSingleFeedItem(entry);
        firstIndex[item] = index;
        items.add(item);
        continue;
      }
      final key = '${title.toLowerCase()}|${entry.thread.author.trim()}';
      (rowsByKey[key] ??= <_NovelRow>[]).add(
        _NovelRow(index: index, entry: entry),
      );
    }
    for (final rows in rowsByKey.values) {
      if (rows.length < 2) {
        final single = UpdatesSingleFeedItem(rows.single.entry);
        firstIndex[single] = rows.single.index;
        items.add(single);
        continue;
      }
      // Newest activity first inside the merged work.
      rows.sort((left, right) {
        final byTime = _compareTimesDesc(
          left.entry.postedTime,
          right.entry.postedTime,
        );
        if (byTime != 0) return byTime;
        return left.entry.tid.compareTo(right.entry.tid);
      });
      final item = UpdatesWorkFeedItem(
        title: _novelSanitizer.sanitize(rows.first.entry.subject).trim(),
        chapters: [
          for (final row in rows) UpdatesFeedChapter(entry: row.entry),
        ],
      );
      firstIndex[item] = rows
          .map((row) => row.index)
          .reduce((left, right) => left < right ? left : right);
      items.add(item);
    }
  }

  static int _compareTimesDesc(DateTime? left, DateTime? right) {
    if (left == null && right == null) return 0;
    if (left == null) return 1;
    if (right == null) return -1;
    return right.compareTo(left);
  }

  /// Orders merged rows by their newest activity. When any row time is
  /// unknown the feed's own order (first occurrence) wins, mirroring the
  /// fallback in [UpdatesFeedMerge].
  static List<UpdatesFeedItem> _orderByRecency(
    List<UpdatesFeedItem> items,
    Map<UpdatesFeedItem, int> firstIndex,
    List<UpdatesFeedEntry> entries,
  ) {
    if (entries.every((entry) => entry.postedTime != null)) {
      final decorated = items
          .map((item) => MapEntry(item, firstIndex[item] ?? 0))
          .toList();
      decorated.sort((left, right) {
        final leftTime = left.key.latestTime;
        final rightTime = right.key.latestTime;
        if (leftTime != null && rightTime != null && leftTime != rightTime) {
          return rightTime.compareTo(leftTime);
        }
        return left.value.compareTo(right.value);
      });
      return decorated.map((entry) => entry.key).toList(growable: false);
    }
    items.sort((left, right) {
      final leftIndex = firstIndex[left] ?? 0;
      final rightIndex = firstIndex[right] ?? 0;
      return leftIndex.compareTo(rightIndex);
    });
    return items;
  }
}

class _ComicChapter {
  const _ComicChapter({
    required this.entry,
    required this.index,
    required this.bookName,
    this.label,
    this.chapterNumber,
  });

  final UpdatesFeedEntry entry;
  final int index;
  final String bookName;
  final String? label;
  final double? chapterNumber;
}

class _NovelRow {
  const _NovelRow({required this.index, required this.entry});

  final int index;
  final UpdatesFeedEntry entry;
}
