import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:yuri300/app/startup/udp_log_broadcaster.dart';
import 'package:yuri300/core/network/yamibo_forum_client_provider.dart';
import 'package:yuri300/features/forum/data/providers/forum_display_repository_providers.dart';
import 'package:yuri300/features/updates/domain/updates_feed_models.dart';
import 'package:yamibo_forum_client/yamibo_forum_client_contracts.dart';

final updatesFeedControllerProvider = AsyncNotifierProvider.autoDispose
    .family<UpdatesFeedController, UpdatesFeedSnapshot, UpdatesFeedBoard>(
      (board) => UpdatesFeedController(board),
    );

/// Loads one board's update feed page by page. The novel board is the
/// 轻小说 sub-board (single fid); its server type filters drive the filter
/// row through [UpdatesFeedSnapshot.typeFilters].
class UpdatesFeedController extends AsyncNotifier<UpdatesFeedSnapshot> {
  UpdatesFeedController(this._board);

  final UpdatesFeedBoard _board;
  int _requestGeneration = 0;

  /// Snapshots already loaded per (sort, type filter) selection, so switching
  /// back to a visited selection is instant instead of a full re-fetch.
  final Map<String, UpdatesFeedSnapshot> _selectionSnapshots =
      <String, UpdatesFeedSnapshot>{};

  @override
  FutureOr<UpdatesFeedSnapshot> build() async {
    final scope = ref.watch(yamiboForumSourceScopeProvider);
    final repository = ref.watch(forumDisplayRepositoryProvider);
    _requestGeneration++;
    ref.onDispose(() => _requestGeneration++);
    return _remember(
      await _loadPages(
        scope: scope,
        repository: repository,
        previous: null,
        sort: UpdatesFeedSort.newThreads,
        typeId: null,
      ),
    );
  }

  Future<void> refresh({bool forceNetwork = false}) async {
    final current = state.value;
    if (current == null) {
      return;
    }
    await _replace(
      previous: null,
      sort: current.sort,
      typeId: current.typeId,
      primaryUrl: current.primaryFilterUrl,
      forceNetwork: forceNetwork,
    );
  }

  bool _loadingMore = false;

  Future<void> loadMore() async {
    final current = state.value;
    if (_loadingMore || current == null || !current.hasMore) {
      return;
    }
    _loadingMore = true;
    try {
      final scope = ref.read(yamiboForumSourceScopeProvider);
      final repository = ref.read(forumDisplayRepositoryProvider);
      final generation = ++_requestGeneration;
      final next = await AsyncValue.guard(
        () => _loadPages(
          scope: scope,
          repository: repository,
          previous: current,
          sort: current.sort,
          typeId: current.typeId,
          primaryUrl: current.primaryFilterUrl,
        ),
      );
      if (_isCurrent(scope, generation)) {
        state = next;
        final loaded = next.value;
        if (loaded != null) _remember(loaded);
      }
    } finally {
      _loadingMore = false;
    }
  }

  /// Passing an empty [typeId] clears the type filter; an empty
  /// [primaryUrl] clears a selected server nav filter.
  Future<void> updateSelection({
    UpdatesFeedSort? sort,
    String? typeId,
    String? primaryUrl,
  }) async {
    final current = state.value;
    if (current == null) {
      return;
    }
    final nextSort = sort ?? current.sort;
    final nextTypeId = switch (typeId) {
      null => current.typeId,
      '' => null,
      _ => typeId,
    };
    final nextPrimaryUrl = switch (primaryUrl) {
      null => current.primaryFilterUrl,
      '' => null,
      _ => primaryUrl,
    };
    if (nextSort == current.sort &&
        nextTypeId == current.typeId &&
        nextPrimaryUrl == current.primaryFilterUrl) {
      return;
    }
    final cached =
        _selectionSnapshots[_selectionKey(
          nextSort,
          nextTypeId,
          nextPrimaryUrl,
        )];
    if (cached != null) {
      // Revisit of an already loaded selection: swap the snapshot in without
      // blanking the list or touching the network.
      state = AsyncData(cached);
      return;
    }
    await _replace(
      previous: null,
      sort: nextSort,
      typeId: nextTypeId,
      primaryUrl: nextPrimaryUrl,
    );
  }

  Future<void> _replace({
    required UpdatesFeedSnapshot? previous,
    required UpdatesFeedSort sort,
    required String? typeId,
    String? primaryUrl,
    bool forceNetwork = false,
  }) async {
    final scope = ref.read(yamiboForumSourceScopeProvider);
    final repository = ref.read(forumDisplayRepositoryProvider);
    final generation = ++_requestGeneration;
    final current = state.value;
    if (current == null) {
      state = const AsyncLoading();
    } else {
      // Keep the loaded rows visible while the new selection loads; the
      // chips move immediately so the tap still feels instant.
      state = AsyncData(
        current.copyWithSelection(
          sort: sort,
          typeId: typeId,
          primaryFilterUrl: primaryUrl,
        ),
      );
    }
    final next = await AsyncValue.guard(
      () => _loadPages(
        scope: scope,
        repository: repository,
        previous: previous,
        sort: sort,
        typeId: typeId,
        primaryUrl: primaryUrl,
        cachePolicy: forceNetwork
            ? CacheLoadPolicy.networkFirst
            : CacheLoadPolicy.cacheFirst,
      ),
    );
    if (_isCurrent(scope, generation)) {
      state = next;
      final loaded = next.value;
      if (loaded != null) _remember(loaded);
    }
  }

  Future<UpdatesFeedSnapshot> _loadPages({
    required Yuri300ForumSourceScope scope,
    required ForumDisplayRepository repository,
    required UpdatesFeedSnapshot? previous,
    required UpdatesFeedSort sort,
    required String? typeId,
    String? primaryUrl,
    CacheLoadPolicy cachePolicy = CacheLoadPolicy.cacheFirst,
  }) async {
    // UDP 观测点：记录更新流加载开始（版块 + 排序），用于定位「更新在加载、
    // 同时多个小说在后台同步章节」的叠加场景。诊断尽力而为，不影响业务。
    UdpLogBroadcaster.broadcast(
      'updates',
      'load board=$_board sort=${sort.name} hasPrevious=${previous != null}',
    );
    final base =
        previous ??
        UpdatesFeedSnapshot(
          sort: sort,
          typeId: typeId,
          primaryFilterUrl: primaryUrl,
          pagesByFid: const <String, int>{},
          hasMoreByFid: const <String, bool>{},
          entriesByFid: const <String, List<UpdatesFeedEntry>>{},
          typeFilters: const <ForumDisplayFilterItem>[],
        );

    // On a follow-up page only fetch boards that still report more rows.
    final targetFids = previous == null
        ? _board.fids
        : _board.fids.where((fid) => previous.hasMoreByFid[fid] ?? false);
    final results = await Future.wait(
      targetFids.map((fid) async {
        final page = (previous?.pagesByFid[fid] ?? 0) + 1;
        try {
          final result = await repository.getForumDisplayByQuery(
            UpdatesFeedQuery.build(
              fid: fid,
              page: page,
              sort: sort,
              typeId: typeId,
              primaryUrl: primaryUrl,
            ),
            cachePolicy: cachePolicy,
          );
          if (result case DataReadSuccess<
            ForumDisplayData,
            ForumDisplayReadCapabilities
          >(
            :final data,
            :final capabilities,
          )) {
            return _BoardRead(
              fid: fid,
              page: page,
              data: data,
              supportsFilters: capabilities.supports(
                ForumDisplayCapability.filters,
              ),
            );
          }
          return _BoardRead(
            fid: fid,
            page: page,
            failure:
                (result
                        as DataReadFailure<
                          ForumDisplayData,
                          ForumDisplayReadCapabilities
                        >)
                    .diagnosticMessage,
          );
        } catch (error) {
          return _BoardRead(fid: fid, page: page, failure: error.toString());
        }
      }),
    );

    _ensureCurrent(scope);

    var snapshot = base;
    final failures = <String>[];
    final todayPostsByFid = <String, int>{};
    var primaryFilters = const <ForumDisplayFilterItem>[];
    for (final read in results) {
      final data = read.data;
      if (data == null) {
        failures.add(read.failure ?? '');
        continue;
      }
      if (data.todayPosts > 0) {
        todayPostsByFid[read.fid] = data.todayPosts;
      }
      snapshot = snapshot.withPage(
        fid: read.fid,
        page: data.currentPage > 0 ? data.currentPage : read.page,
        hasMore: data.hasMore,
        entries: UpdatesFeedEntries.from(fid: read.fid, threads: data.threads),
      );
      if (snapshot.typeFilters.isEmpty &&
          read.supportsFilters &&
          read.fid == _board.fids.first) {
        snapshot = snapshot.withTypeFilters(data.typeFilters);
      }
      if (primaryFilters.isEmpty &&
          read.supportsFilters &&
          read.fid == _board.fids.first) {
        primaryFilters = data.primaryFilters;
      }
    }
    snapshot = snapshot.withBoardMetadata(
      todayPostsByFid: todayPostsByFid,
      primaryFilters: primaryFilters,
    );
    return snapshot.withErrorMessage(
      failures.isEmpty ? null : failures.join('\n'),
    );
  }

  bool _isCurrent(Yuri300ForumSourceScope scope, int generation) =>
      ref.mounted && scope.isCurrent && generation == _requestGeneration;

  static String _selectionKey(
    UpdatesFeedSort sort,
    String? typeId,
    String? primaryUrl,
  ) => '${sort.name}|${typeId ?? ''}|${primaryUrl ?? ''}';

  UpdatesFeedSnapshot _remember(UpdatesFeedSnapshot snapshot) {
    _selectionSnapshots[_selectionKey(
          snapshot.sort,
          snapshot.typeId,
          snapshot.primaryFilterUrl,
        )] =
        snapshot;
    return snapshot;
  }

  void _ensureCurrent(Yuri300ForumSourceScope scope) {
    if (!ref.mounted || !scope.isCurrent) {
      throw StateError('forum_source_scope_expired');
    }
  }
}

class _BoardRead {
  const _BoardRead({
    required this.fid,
    required this.page,
    this.data,
    this.supportsFilters = false,
    this.failure,
  });

  final String fid;
  final int page;
  final ForumDisplayData? data;
  final bool supportsFilters;
  final String? failure;
}
