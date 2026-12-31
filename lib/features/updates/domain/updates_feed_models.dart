import 'package:yamibo_forum_client/yamibo_forum_client_contracts.dart';

import 'updates_thread_time_parser.dart';

/// Boards whose thread list feeds the real-time update page.
///
/// The novel feed covers only the 轻小说 sub-board (fid 55) inside 文学区,
/// per the product decision to replace the whole-literature fetch with the
/// light-novel board and its own type filters.
enum UpdatesFeedBoard {
  comic(fids: <String>['30']),
  novel(fids: <String>['55']);

  const UpdatesFeedBoard({required this.fids});

  final List<String> fids;
}

/// Server-side ordering for the update feed.
enum UpdatesFeedSort {
  /// Newest threads first (`filter=dateline&orderby=dateline`), the ordering
  /// the 300X catalog used for its updated section.
  newThreads(
    serverParameters: <String, String>{
      'filter': 'dateline',
      'orderby': 'dateline',
    },
  ),

  /// Recently replied threads first, which surfaces in-thread chapter updates.
  lastReply(
    serverParameters: <String, String>{
      'filter': 'lastpost',
      'orderby': 'lastpost',
    },
  ),

  /// Hottest threads first (`filter=heat&orderby=heats`), the 热度 view the
  /// 300X catalog toggled between 最新 and 热度.
  hot(
    serverParameters: <String, String>{
      'filter': 'heat',
      'orderby': 'heats',
    },
  ),

  /// Digest (精华) threads only.
  digest(
    serverParameters: <String, String>{
      'filter': 'digest',
      'digest': '1',
    },
  );

  const UpdatesFeedSort({required this.serverParameters});

  final Map<String, String> serverParameters;
}

/// Builds the forumdisplay query for one feed page.
abstract final class UpdatesFeedQuery {
  static ForumDisplayQuery build({
    required String fid,
    required int page,
    required UpdatesFeedSort sort,
    String? typeId,
    String? primaryUrl,
  }) {
    final primary = primaryUrl?.trim();
    if (primary != null && primary.isNotEmpty) {
      // A server nav filter owns the whole query: the URL parses back into
      // request parameters with zero new protocol (300X parity).
      final parsed = ForumDisplayQuery.fromUrl(primary, fallbackFid: fid);
      return ForumDisplayQuery(
        fid: fid,
        page: page,
        parameters: parsed.parameters,
      );
    }
    final parameters = <String, String>{...sort.serverParameters};
    final type = typeId?.trim();
    if (type != null && type.isNotEmpty) {
      parameters['filter'] = 'typeid';
      parameters['typeid'] = type;
      // The typeid view owns the filter slot and only understands thread
      // orderings; the exclusive heat/digest views' extra parameters do
      // not apply on top of it.
      final orderby = parameters['orderby'];
      if (orderby != 'dateline' && orderby != 'lastpost') {
        parameters.remove('orderby');
      }
      parameters.remove('digest');
    }
    return ForumDisplayQuery(fid: fid, page: page, parameters: parameters);
  }
}

/// One thread row together with the board it came from, because
/// [ForumThreadSummary] does not carry its fid.
class UpdatesFeedEntry {
  const UpdatesFeedEntry({
    required this.fid,
    required this.thread,
    this.postedTime,
  });

  final String fid;
  final ForumThreadSummary thread;
  final DateTime? postedTime;

  String get tid => thread.tid;
  String get subject => thread.subject;
}

/// Accumulated feed pages for one board and sort/filter selection.
class UpdatesFeedSnapshot {
  const UpdatesFeedSnapshot({
    required this.sort,
    required this.typeId,
    required this.pagesByFid,
    required this.hasMoreByFid,
    required this.entriesByFid,
    required this.typeFilters,
    this.primaryFilters = const <ForumDisplayFilterItem>[],
    this.primaryFilterUrl,
    this.todayPostsByFid = const <String, int>{},
    this.errorMessage,
  });

  final UpdatesFeedSort sort;
  final String? typeId;
  final Map<String, int> pagesByFid;
  final Map<String, bool> hasMoreByFid;
  final Map<String, List<UpdatesFeedEntry>> entriesByFid;
  final List<ForumDisplayFilterItem> typeFilters;

  /// Server nav filters (`.dhnav_box` links) offered by the board.
  final List<ForumDisplayFilterItem> primaryFilters;

  /// URL of the selected server nav filter; null when a sort/type selection
  /// drives the query instead.
  final String? primaryFilterUrl;

  /// Per-board "今日更新" counters parsed from the board header.
  final Map<String, int> todayPostsByFid;
  final String? errorMessage;

  bool get hasMore => hasMoreByFid.values.any((value) => value);

  bool get isEmpty => entriesByFid.values.every((entries) => entries.isEmpty);

  /// Sum of the per-board today counters for the feed header.
  int get todayPostsTotal =>
      todayPostsByFid.values.fold(0, (sum, value) => sum + value);

  /// Threads from all boards of the snapshot merged into one display order.
  List<UpdatesFeedEntry> get mergedEntries =>
      UpdatesFeedMerge.merge(entriesByFid.values.toList(growable: false));

  UpdatesFeedSnapshot withPage({
    required String fid,
    required int page,
    required bool hasMore,
    required List<UpdatesFeedEntry> entries,
  }) {
    final merged = <String, List<UpdatesFeedEntry>>{};
    for (final entry in entriesByFid.entries) {
      merged[entry.key] = entry.value;
    }
    final previous = merged[fid] ?? const <UpdatesFeedEntry>[];
    final seen = previous.map((entry) => entry.tid).toSet();
    final appended = <UpdatesFeedEntry>[
      ...previous,
      for (final entry in entries)
        if (seen.add(entry.tid)) entry,
    ];
    merged[fid] = appended;
    return UpdatesFeedSnapshot(
      sort: sort,
      typeId: typeId,
      pagesByFid: <String, int>{...pagesByFid, fid: page},
      hasMoreByFid: <String, bool>{...hasMoreByFid, fid: hasMore},
      entriesByFid: merged,
      typeFilters: typeFilters,
      primaryFilters: primaryFilters,
      primaryFilterUrl: primaryFilterUrl,
      todayPostsByFid: todayPostsByFid,
      errorMessage: errorMessage,
    );
  }

  /// Returns this snapshot under a different selection identity while
  /// keeping the loaded rows, so filter chips can move immediately instead
  /// of blanking the list until the new selection arrives.
  UpdatesFeedSnapshot copyWithSelection({
    required UpdatesFeedSort sort,
    required String? typeId,
    String? primaryFilterUrl,
  }) {
    return UpdatesFeedSnapshot(
      sort: sort,
      typeId: typeId,
      pagesByFid: pagesByFid,
      hasMoreByFid: hasMoreByFid,
      entriesByFid: entriesByFid,
      typeFilters: typeFilters,
      primaryFilters: primaryFilters,
      primaryFilterUrl: primaryFilterUrl ?? this.primaryFilterUrl,
      todayPostsByFid: todayPostsByFid,
      errorMessage: errorMessage,
    );
  }

  UpdatesFeedSnapshot withErrorMessage(String? message) {
    return UpdatesFeedSnapshot(
      sort: sort,
      typeId: typeId,
      pagesByFid: pagesByFid,
      hasMoreByFid: hasMoreByFid,
      entriesByFid: entriesByFid,
      typeFilters: typeFilters,
      primaryFilters: primaryFilters,
      primaryFilterUrl: primaryFilterUrl,
      todayPostsByFid: todayPostsByFid,
      errorMessage: message,
    );
  }

  UpdatesFeedSnapshot withTypeFilters(List<ForumDisplayFilterItem> filters) {
    return UpdatesFeedSnapshot(
      sort: sort,
      typeId: typeId,
      pagesByFid: pagesByFid,
      hasMoreByFid: hasMoreByFid,
      entriesByFid: entriesByFid,
      typeFilters: filters,
      primaryFilters: primaryFilters,
      primaryFilterUrl: primaryFilterUrl,
      todayPostsByFid: todayPostsByFid,
      errorMessage: errorMessage,
    );
  }

  /// Attaches board-level metadata (today counters, server nav filters)
  /// collected from the loaded pages.
  UpdatesFeedSnapshot withBoardMetadata({
    Map<String, int>? todayPostsByFid,
    List<ForumDisplayFilterItem>? primaryFilters,
  }) {
    return UpdatesFeedSnapshot(
      sort: sort,
      typeId: typeId,
      pagesByFid: pagesByFid,
      hasMoreByFid: hasMoreByFid,
      entriesByFid: entriesByFid,
      typeFilters: typeFilters,
      primaryFilters: primaryFilters ?? this.primaryFilters,
      primaryFilterUrl: primaryFilterUrl,
      todayPostsByFid: todayPostsByFid ?? this.todayPostsByFid,
      errorMessage: errorMessage,
    );
  }
}

/// Builds feed entries from parsed rows, attaching the list time so merged
/// boards can be ordered.
abstract final class UpdatesFeedEntries {
  static const UpdatesThreadTimeParser _parser = UpdatesThreadTimeParser();

  static List<UpdatesFeedEntry> from({
    required String fid,
    required List<ForumThreadSummary> threads,
  }) {
    return threads
        .map(
          (thread) => UpdatesFeedEntry(
            fid: fid,
            thread: thread,
            postedTime: _parser.parse(thread.dateline),
          ),
        )
        .toList(growable: false);
  }
}

/// Merges per-board lists the way the 300X updated section did: sort when the
/// row times are trustworthy, otherwise interleave to mix both boards.
abstract final class UpdatesFeedMerge {
  static List<UpdatesFeedEntry> merge(List<List<UpdatesFeedEntry>> sources) {
    final nonEmpty = sources.where((source) => source.isNotEmpty).toList();
    if (nonEmpty.isEmpty) {
      return const <UpdatesFeedEntry>[];
    }
    if (nonEmpty.length == 1) {
      return nonEmpty.single;
    }

    final flat = nonEmpty.expand((source) => source).toList();
    if (flat.every((entry) => entry.postedTime != null)) {
      // Decorate with the pre-sort position so equal timestamps keep the
      // board order instead of relying on List.sort stability.
      final decorated = <_TimedEntry>[
        for (var index = 0; index < flat.length; index++)
          _TimedEntry(flat[index], index),
      ];
      decorated.sort((left, right) {
        final byTime = right.entry.postedTime!.compareTo(
          left.entry.postedTime!,
        );
        return byTime != 0 ? byTime : left.index.compareTo(right.index);
      });
      return decorated.map((item) => item.entry).toList(growable: false);
    }

    final interleaved = <UpdatesFeedEntry>[];
    final maxLength = nonEmpty.fold<int>(
      0,
      (current, source) => source.length > current ? source.length : current,
    );
    for (var index = 0; index < maxLength; index++) {
      for (final source in nonEmpty) {
        if (index < source.length) {
          interleaved.add(source[index]);
        }
      }
    }
    return interleaved;
  }
}

class _TimedEntry {
  const _TimedEntry(this.entry, this.index);

  final UpdatesFeedEntry entry;
  final int index;
}
