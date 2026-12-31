import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:yamibo_forum_client/yamibo_forum_client_contracts.dart';
import 'package:yuri300/features/comic/data/providers/comic_providers.dart';
import 'package:yuri300/features/comic/data/services/comic_favorite_ingest_service.dart';
import 'package:yuri300/features/comic/domain/repositories/comic_repository.dart';
import 'package:yuri300/features/comic/presentation/comic_detail_page.dart';
import 'package:yuri300/features/favorites/data/providers/favorite_ingest_providers.dart';
import 'package:yuri300/features/favorites/domain/models/favorite_content_ingest.dart';
import 'package:yuri300/features/favorites/domain/services/library_post_ingest_task_runner.dart';
import 'package:yuri300/features/novel/data/providers/novel_providers.dart';
import 'package:yuri300/features/novel/data/repositories/novel_repository.dart';
import 'package:yuri300/features/novel/data/services/novel_pre_sync_scheduler.dart';
import 'package:yuri300/features/novel/data/services/novel_favorite_ingest_service.dart';
import 'package:yuri300/features/novel/presentation/novel_detail_page.dart';
import 'package:yuri300/features/thread/data/providers/thread_repository_providers.dart';
import 'package:yuri300/features/thread/domain/thread_content_classifier.dart';

/// Opens a forum thread as a library work detail page when the thread is a
/// comic or novel, without adding it to the bookshelf.
///
/// The update feed and the reading history both need "tap an entry, land on
/// the work detail page, then choose to favorite it or open the source
/// thread". The detail adapters read work data, not shelf rows, so the work
/// is provisioned through the same ingest services the favorite sync uses
/// and then immediately removed from the shelf — favoriting stays a manual
/// user action on the detail page. Threads that are not library works (or
/// whose ingest fails) resolve to null so callers fall back to the plain
/// thread view.
class ThreadEntryOpener {
  const ThreadEntryOpener({
    required ThreadRepository threadRepository,
    required ThreadContentClassifier classifier,
    required ComicFavoriteIngestService comicIngest,
    required NovelFavoriteIngestService novelIngest,
    required ComicRepository comicRepository,
    required NovelRepository novelRepository,
    required LibraryPostIngestTaskRunner ingestTaskRunner,
    required NovelPreSyncScheduler preSyncScheduler,
  }) : _threadRepository = threadRepository,
       _classifier = classifier,
       _comicIngest = comicIngest,
       _novelIngest = novelIngest,
       _comicRepository = comicRepository,
       _novelRepository = novelRepository,
       _ingestTaskRunner = ingestTaskRunner,
       _preSyncScheduler = preSyncScheduler;

  final ThreadRepository _threadRepository;
  final ThreadContentClassifier _classifier;
  final ComicFavoriteIngestService _comicIngest;
  final NovelFavoriteIngestService _novelIngest;
  final ComicRepository _comicRepository;
  final NovelRepository _novelRepository;
  final LibraryPostIngestTaskRunner _ingestTaskRunner;
  final NovelPreSyncScheduler _preSyncScheduler;

  /// Resolve [tid] to its novel work and enqueue it for background chapter
  /// pre-sync without opening any page. Used by the updates feed so recently
  /// updated novels hydrate before the user taps in. Non-novel threads and any
  /// failure are ignored silently — the feed never depends on this.
  Future<void> preSyncThreadEntry({required String tid}) async {
    final normalizedTid = tid.trim();
    if (normalizedTid.isEmpty) {
      return;
    }
    try {
      final result = await _threadRepository.getThreadDetail(
        tid: normalizedTid,
        page: 1,
      );
      final detail = switch (result) {
        DataReadFailure<ThreadDetailData, ThreadDetailReadCapabilities>() =>
          null,
        DataReadSuccess<ThreadDetailData, ThreadDetailReadCapabilities>() =>
          result.data,
      };
      if (detail == null) {
        return;
      }
      if (_classifier.classify(fid: detail.fid, typeid: detail.typeid) !=
          ThreadContentKind.novel) {
        return;
      }
      // Same id the metadata parser derives: 'novel:<fid>:<tid>'. Provision
      // the work off-shelf exactly like opening it does, then let the
      // scheduler sync chapters in the background.
      final novelId = 'novel:${detail.fid}:${detail.tid}';
      final existing = await _novelRepository.getDetail(novelId: novelId);
      if (existing == null) {
        await _novelIngest.upsertFromThreadDetail(
          detail: detail,
          favoriteAddedAt: DateTime.now(),
          sourceTagName: null,
        );
        await _novelIngest.removeFromShelf(workId: novelId);
      }
      _preSyncScheduler.enqueue(novelId);
    } catch (_) {
      // Pre-sync is best effort; opening the entry still resolves on demand.
    }
  }

  /// Resolves [tid] into a detail page widget, or null when the thread is
  /// not a comic/novel work, the fetch fails, or provisioning fails.
  Future<Widget?> openThreadEntry({
    required String tid,
    String initialTitle = '',
    String? sourceTagName,
  }) async {
    final normalizedTid = tid.trim();
    if (normalizedTid.isEmpty) {
      return null;
    }
    final ThreadDetailData detail;
    try {
      final result = await _threadRepository.getThreadDetail(
        tid: normalizedTid,
        page: 1,
      );
      switch (result) {
        case DataReadFailure<ThreadDetailData, ThreadDetailReadCapabilities>():
          return null;
        case DataReadSuccess<ThreadDetailData, ThreadDetailReadCapabilities>(
          :final data,
        ):
          detail = data;
      }
    } catch (_) {
      return null;
    }
    if (detail.posts.isEmpty) {
      return null;
    }
    final kind = _classifier.classify(
      fid: detail.fid,
      typeid: detail.typeid,
      tagName: sourceTagName,
    );
    final title = initialTitle.trim().isNotEmpty
        ? initialTitle.trim()
        : detail.subject.trim();
    try {
      return switch (kind) {
        ThreadContentKind.comic => await _openComic(
          detail: detail,
          title: title,
          sourceTagName: sourceTagName,
        ),
        ThreadContentKind.novel => await _openNovel(
          detail: detail,
          title: title,
          sourceTagName: sourceTagName,
        ),
        ThreadContentKind.forum || ThreadContentKind.unknown => null,
      };
    } catch (_) {
      // Provisioning failed (parse error, repository error, ...): let the
      // caller fall back to the plain thread view instead of showing a
      // half-built work page.
      return null;
    }
  }

  Future<Widget> _openComic({
    required ThreadDetailData detail,
    required String title,
    required String? sourceTagName,
  }) async {
    final comicId = RepositoryComicFavoriteIngestService.buildComicWorkId(
      detail.tid,
    );
    final existing = await _comicRepository.getComicDetail(comicId: comicId);
    if (existing == null) {
      await _comicIngest.upsertFromThreadDetail(
        detail: detail,
        favoriteAddedAt: DateTime.now(),
        sourceTagName: sourceTagName,
      );
      // Provisional ingest: the work exists for the detail page but must
      // not appear on the bookshelf — favoriting stays a manual action.
      await _comicIngest.removeFromShelf(workId: comicId);
    }
    // Catalog/episode parsing runs in the background so the detail page
    // fills in chapters as they resolve; the coordinator only emits refresh
    // notifications and never writes shelf rows, so an off-shelf work is
    // safe here.
    final task = ComicAutoRefreshTask(
      comicId: comicId,
      detail: detail,
      favoriteTitle: title,
      sourceFid: detail.fid,
      sourceTypeId: detail.typeid,
      sourceTagName: sourceTagName,
    );
    if (_ingestTaskRunner.canRun(task)) {
      unawaited(
        _ingestTaskRunner
            .runAll(<LibraryPostIngestTask>[task])
            .catchError((_) => LibraryPostIngestTaskReport.empty),
      );
    }
    return ComicDetailPage(comicId: comicId, initialTitle: title);
  }

  Future<Widget> _openNovel({
    required ThreadDetailData detail,
    required String title,
    required String? sourceTagName,
  }) async {
    // Same id the metadata parser derives: 'novel:<fid>:<tid>'.
    final novelId = 'novel:${detail.fid}:${detail.tid}';
    final existing = await _novelRepository.getDetail(novelId: novelId);
    if (existing == null) {
      await _novelIngest.upsertFromThreadDetail(
        detail: detail,
        favoriteAddedAt: DateTime.now(),
        sourceTagName: sourceTagName,
      );
      await _novelIngest.removeFromShelf(workId: novelId);
    }
    // The detail page's hydration controller syncs chapters when opened; no
    // background task is needed here.
    return NovelDetailPage(novelId: novelId, initialTitle: title);
  }
}

final threadEntryOpenerProvider = Provider<ThreadEntryOpener>((ref) {
  return ThreadEntryOpener(
    threadRepository: ref.watch(threadIngestionRepositoryProvider),
    classifier: ref.watch(threadContentClassifierProvider),
    comicIngest: ref.watch(comicFavoriteIngestServiceProvider),
    novelIngest: ref.watch(novelFavoriteIngestServiceProvider),
    comicRepository: ref.watch(comicRepositoryProvider),
    novelRepository: ref.watch(novelRepositoryProvider),
    ingestTaskRunner: ref.watch(libraryPostIngestTaskRunnerProvider),
    preSyncScheduler: ref.read(novelPreSyncSchedulerProvider),
  );
});
