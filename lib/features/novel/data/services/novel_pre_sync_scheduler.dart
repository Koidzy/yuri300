import 'dart:async';
import 'dart:developer' as developer;

import 'package:yuri300/features/novel/data/repositories/novel_repository.dart';
import 'package:yuri300/features/novel/domain/models/novel_chapter_sync_models.dart';
import 'package:yuri300/features/novel/domain/models/novel_source_models.dart';
import 'package:yuri300/features/novel/domain/repositories/novel_source_state_repository.dart';
import 'package:yuri300/features/novel/domain/services/novel_chapter_sync_service.dart';
import 'package:yuri300/features/novel/domain/services/novel_source_metadata_recovery_service.dart';

/// Background pre-sync scheduler for novel chapters.
///
/// Favorited (and recently updated) works are enqueued here while the user is
/// browsing a shelf, so chapters are already local by the time the work is
/// opened instead of costing a multi-minute hydration wait inside the detail
/// page. The queue is strictly serial: one run at a time keeps memory and the
/// forum request rate bounded. Runs are owned by the singleton
/// [NovelChapterSyncService], so leaving the page that enqueued a work never
/// interrupts an in-flight sync — it simply continues and promotes on its own.
class NovelPreSyncScheduler {
  NovelPreSyncScheduler({
    required NovelChapterSyncService Function() syncServiceResolver,
    required NovelSourceStateRepository Function() sourceStateResolver,
    required NovelRepository Function() repositoryResolver,
    required NovelSourceMetadataRecoveryService Function()
    metadataRecoveryResolver,
  }) : _syncServiceResolver = syncServiceResolver,
       _sourceStateResolver = sourceStateResolver,
       _repositoryResolver = repositoryResolver,
       _metadataRecoveryResolver = metadataRecoveryResolver;

  final NovelChapterSyncService Function() _syncServiceResolver;
  final NovelSourceStateRepository Function() _sourceStateResolver;
  final NovelRepository Function() _repositoryResolver;
  final NovelSourceMetadataRecoveryService Function() _metadataRecoveryResolver;

  final List<String> _queue = <String>[];
  final Set<String> _enqueued = <String>{};
  bool _pumping = false;
  bool _disposed = false;

  /// Queue a single novel for background chapter hydration. Works already
  /// queued or currently running are ignored, so repeated shelf visits never
  /// stack duplicate runs.
  void enqueue(String novelId) {
    if (_disposed) {
      return;
    }
    final id = novelId.trim();
    if (id.isEmpty || _enqueued.contains(id)) {
      return;
    }
    _enqueued.add(id);
    _queue.add(id);
    _pump();
  }

  /// Queue many novels, preserving the given order.
  void enqueueAll(Iterable<String> novelIds) {
    for (final novelId in novelIds) {
      enqueue(novelId);
    }
  }

  /// Works waiting in the queue plus the one currently being processed.
  int get pendingCount => _queue.length + (_pumping ? 1 : 0);

  void _pump() {
    if (_pumping || _disposed || _queue.isEmpty) {
      return;
    }
    _pumping = true;
    unawaited(
      _drain().whenComplete(() {
        _pumping = false;
        _pump();
      }),
    );
  }

  Future<void> _drain() async {
    while (_queue.isNotEmpty && !_disposed) {
      final novelId = _queue.removeAt(0);
      _enqueued.remove(novelId);
      try {
        await _syncOne(novelId);
      } catch (error, stackTrace) {
        // A single work failing (WAF block, missing source row, offline) must
        // not stall the rest of the queue; the detail page can still retry it
        // manually with full progress UI.
        developer.log(
          'Novel pre-sync skipped for $novelId',
          name: 'NovelPreSync',
          error: error,
          stackTrace: stackTrace,
        );
      }
    }
  }

  Future<void> _syncOne(String novelId) async {
    final sourceState = await _sourceStateResolver().getSourceState(
      novelId: novelId,
    );
    if (sourceState == null) {
      return;
    }
    // Already hydrated, or the detail page is driving a run right now: skip so
    // the pre-sync never competes with a user-initiated sync.
    if (sourceState.hydrationState == NovelChapterHydrationState.ready ||
        sourceState.hydrationState == NovelChapterHydrationState.hydrating) {
      return;
    }
    var publisherId = sourceState.publisherId?.trim() ?? '';
    if (publisherId.isEmpty) {
      // Mirror the detail page: recover publisher metadata once before giving
      // up, otherwise the work would need a manual open anyway.
      await _metadataRecoveryResolver().recover(novelId);
      final recovered = await _sourceStateResolver().getSourceState(
        novelId: novelId,
      );
      publisherId = recovered?.publisherId?.trim() ?? '';
    }
    if (publisherId.isEmpty) {
      return;
    }
    final detail = await _repositoryResolver().getDetail(novelId: novelId);
    final tid = detail?.sourceTid.trim() ?? '';
    if (tid.isEmpty) {
      return;
    }
    final syncService = _syncServiceResolver();
    if (syncService.hasActiveRun(novelId)) {
      return;
    }
    await syncService.synchronize(
      NovelChapterSyncRequest(
        novelId: novelId,
        tid: tid,
        publisherId: publisherId,
        mode: NovelChapterSyncMode.initialFull,
        checkpoint: sourceState.checkpoint,
      ),
    );
  }

  void dispose() {
    _disposed = true;
    _queue.clear();
    _enqueued.clear();
  }
}
