import 'dart:convert';
import 'dart:math' as math;

import 'package:sqflite/sqflite.dart';
import 'package:yuri300/core/persistence/app_database.dart';
import 'package:yuri300/features/novel/domain/models/novel_chapter_sync_models.dart';
import 'package:yuri300/features/novel/domain/models/novel_source_models.dart';
import 'package:yuri300/features/novel/domain/models/novel_thread_models.dart';
import 'package:yuri300/features/novel/domain/repositories/novel_chapter_sync_repository.dart';

class SqfliteNovelChapterSyncRepository implements NovelChapterSyncRepository {
  const SqfliteNovelChapterSyncRepository(this._dbFuture);

  static const String _contentType = 'novel';

  /// promote 分块读取暂存行的块大小。raw_html / plain_text 单行可达数百 KB，
  /// 旧实现一次性把所有章节正文拉进 Dart 堆，长目录在 promote 阶段会形成
  /// 几百 MB 的瞬时峰值并触发 Android OOM 闪退。
  static const int _promoteChunkSize = 24;

  final Future<Database> _dbFuture;

  @override
  Future<void> beginRun({
    required String runId,
    required String novelId,
    required NovelChapterSyncMode mode,
  }) async {
    _requireText(runId, 'runId');
    final normalizedNovelId = _requireText(novelId, 'novelId');
    final db = await _dbFuture;
    await db.transaction((txn) async {
      await txn.delete(
        AppDatabase.novelEpisodeSyncStagingTable,
        where: 'novel_id = ?',
        whereArgs: <Object?>[normalizedNovelId],
      );
      final isInitial = mode == NovelChapterSyncMode.initialFull;
      final updated = await txn.update(
        AppDatabase.novelSourceStateTable,
        <String, Object?>{
          if (isInitial)
            'hydration_state':
                NovelChapterHydrationState.hydrating.storageValue,
          'last_error': null,
        },
        where: isInitial
            ? 'novel_id = ?'
            : 'novel_id = ? AND hydration_state = ?',
        whereArgs: <Object?>[
          normalizedNovelId,
          if (!isInitial) NovelChapterHydrationState.ready.storageValue,
        ],
      );
      if (updated != 1) {
        throw StateError(
          isInitial
              ? 'Novel source state does not exist: $normalizedNovelId'
              : 'Novel source state is not ready for incremental sync: '
                    '$normalizedNovelId',
        );
      }
    });
  }

  @override
  Future<void> stageEpisodes({
    required String runId,
    required List<NovelEpisodeDraft> episodes,
  }) async {
    if (episodes.isEmpty) {
      return;
    }
    final normalizedRunId = _requireText(runId, 'runId');
    final novelId = _requireText(
      episodes.first.novelId,
      'episodes.first.novelId',
    );
    if (episodes.any((episode) => episode.novelId.trim() != novelId)) {
      throw StateError('A staging batch cannot contain multiple novels.');
    }

    final now = DateTime.now().millisecondsSinceEpoch;
    final db = await _dbFuture;
    await db.transaction((txn) async {
      final batch = txn.batch();
      for (final draft in episodes) {
        batch.insert(
          AppDatabase.novelEpisodeSyncStagingTable,
          <String, Object?>{
            'run_id': normalizedRunId,
            'novel_id': novelId,
            'episode_id': _requireText(draft.episodeId, 'draft.episodeId'),
            'source_tid': _requireText(draft.sourceTid, 'draft.sourceTid'),
            'source_pid': _requireText(draft.sourcePid, 'draft.sourcePid'),
            'author_filtered_page': draft.sourcePage,
            'episode_title': _requireText(
              draft.episodeTitle,
              'draft.episodeTitle',
            ),
            'order_index': draft.orderIndex,
            'dateline_text': _trimToNull(draft.datelineText),
            'raw_html': draft.rawHtml,
            'plain_text': draft.plainText,
            'paragraph_json': jsonEncode(draft.paragraphs),
            'created_at': now,
          },
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
      }
      await batch.commit(noResult: true);
    });
  }

  @override
  Future<NovelChapterSyncResult> promote({
    required String runId,
    required NovelChapterSyncRequest request,
    required NovelChapterSyncCheckpoint checkpoint,
    required int fetchedPages,
    String? sourceTitle,
  }) async {
    final normalizedRunId = _requireText(runId, 'runId');
    final normalizedNovelId = _requireText(request.novelId, 'request.novelId');
    if (checkpoint.novelId != normalizedNovelId ||
        checkpoint.publisherId.trim() != request.publisherId.trim()) {
      throw StateError('Novel chapter checkpoint does not match its request.');
    }
    final db = await _dbFuture;
    return db.transaction((txn) async {
      // 只先取 rowid 列表（很小），正文按块读取，避免整表正文同时驻留内存。
      final stagedKeys = await txn.query(
        AppDatabase.novelEpisodeSyncStagingTable,
        columns: const <String>['rowid AS rid', 'order_index', 'episode_id'],
        where: 'run_id = ? AND novel_id = ?',
        whereArgs: <Object?>[normalizedRunId, normalizedNovelId],
        orderBy: 'order_index ASC, rowid ASC',
      );
      if (stagedKeys.isEmpty) {
        throw StateError('Novel chapter synchronization produced no chapters.');
      }

      final existingRows = await txn.query(
        AppDatabase.workEpisodesTable,
        columns: const <String>['episode_id', 'order_index'],
        where: 'work_id = ? AND content_type = ?',
        whereArgs: <Object?>[normalizedNovelId, _contentType],
      );
      final existingOrderById = <String, int>{
        for (final row in existingRows)
          row['episode_id'] as String: (row['order_index'] as num).toInt(),
      };
      final existingIds = existingOrderById.keys.toSet();
      final existingContentIds = <String>{
        for (final row in await txn.query(
          AppDatabase.novelEpisodeContentTable,
          columns: const <String>['episode_id'],
        ))
          row['episode_id'] as String,
      };
      final stagedIds = <String>{};
      var insertedCount = 0;
      var updatedCount = 0;
      var nextOrderIndex = existingOrderById.values.fold<int>(
        0,
        (next, orderIndex) => orderIndex >= next ? orderIndex + 1 : next,
      );
      final now = checkpoint.completedAt.millisecondsSinceEpoch;
      final isIncremental = request.mode == NovelChapterSyncMode.incremental;

      for (
        var start = 0;
        start < stagedKeys.length;
        start += _promoteChunkSize
      ) {
        final stop = math.min(start + _promoteChunkSize, stagedKeys.length);
        final rids = <int>[
          for (var i = start; i < stop; i++)
            (stagedKeys[i]['rid'] as num).toInt(),
        ];
        final placeholders = List<String>.filled(rids.length, '?').join(',');
        final chunkRows = await txn.rawQuery(
          'SELECT rowid AS _rid, * FROM '
          '${AppDatabase.novelEpisodeSyncStagingTable} '
          'WHERE rowid IN ($placeholders)',
          rids,
        );
        final rowByRid = <int, Map<String, Object?>>{
          for (final row in chunkRows) (row['_rid'] as num).toInt(): row,
        };
        final batch = txn.batch();
        for (final rid in rids) {
          final row = rowByRid[rid];
          if (row == null) {
            continue;
          }
          final episodeId = row['episode_id'] as String;
          stagedIds.add(episodeId);
          final existingOrderIndex = existingOrderById[episodeId];
          final orderIndex = isIncremental
              ? existingOrderIndex ?? nextOrderIndex++
              : (row['order_index'] as num).toInt();
          if (existingOrderIndex != null) {
            updatedCount++;
          } else {
            insertedCount++;
          }
          // Update in place on old SQLite too. REPLACE would perform a
          // delete/insert pair and cascade-delete bookmarks.
          final episodeValues = <String, Object?>{
            'work_id': normalizedNovelId,
            'content_type': _contentType,
            'source_tid': row['source_tid'],
            'source_pid': row['source_pid'],
            'source_page': row['author_filtered_page'],
            'episode_title': row['episode_title'],
            'order_index': orderIndex,
            'dateline_text': row['dateline_text'],
          };
          if (existingIds.contains(episodeId)) {
            batch.update(
              AppDatabase.workEpisodesTable,
              episodeValues,
              where: 'episode_id = ?',
              whereArgs: <Object?>[episodeId],
            );
          } else {
            batch.insert(AppDatabase.workEpisodesTable, <String, Object?>{
              'episode_id': episodeId,
              ...episodeValues,
            });
          }
          final contentValues = <String, Object?>{
            'raw_html': row['raw_html'],
            'plain_text': row['plain_text'],
            'paragraph_json': row['paragraph_json'],
            'updated_at': now,
          };
          if (existingContentIds.contains(episodeId)) {
            batch.update(
              AppDatabase.novelEpisodeContentTable,
              contentValues,
              where: 'episode_id = ?',
              whereArgs: <Object?>[episodeId],
            );
          } else {
            existingContentIds.add(episodeId);
            batch.insert(
              AppDatabase.novelEpisodeContentTable,
              <String, Object?>{'episode_id': episodeId, ...contentValues},
            );
          }
        }
        await batch.commit(noResult: true);
      }

      if (!isIncremental) {
        final staleIds = existingIds.difference(stagedIds);
        if (staleIds.isNotEmpty) {
          final batch = txn.batch();
          for (final staleId in staleIds) {
            batch.delete(
              AppDatabase.workEpisodesTable,
              where: 'episode_id = ? AND work_id = ? AND content_type = ?',
              whereArgs: <Object?>[staleId, normalizedNovelId, _contentType],
            );
            batch.delete(
              AppDatabase.novelEpisodeContentTable,
              where: 'episode_id = ?',
              whereArgs: <Object?>[staleId],
            );
          }
          await batch.commit(noResult: true);
        }
      }
      await _pruneDuplicateAndEmptyEpisodes(txn, normalizedNovelId);

      final sourceStateUpdated = await txn.rawUpdate(
        '''
        UPDATE ${AppDatabase.novelSourceStateTable}
        SET publisher_id = COALESCE(publisher_id, ?),
            hydration_state = ?,
            chapters_hydrated_at = CASE
              WHEN ? = ? THEN ?
              ELSE COALESCE(chapters_hydrated_at, ?)
            END,
            last_completed_author_page = ?,
            last_seen_pid = ?,
            last_sync_at = ?,
            last_error = NULL
        WHERE novel_id = ?
          AND (publisher_id IS NULL OR publisher_id = ?)
        ''',
        <Object?>[
          request.publisherId.trim(),
          NovelChapterHydrationState.ready.storageValue,
          request.mode.name,
          NovelChapterSyncMode.initialFull.name,
          now,
          now,
          checkpoint.lastCompletedAuthorPage,
          _trimToNull(checkpoint.lastSeenPid),
          now,
          normalizedNovelId,
          request.publisherId.trim(),
        ],
      );
      if (sourceStateUpdated != 1) {
        throw StateError(
          'Novel source state is missing or publisher identity changed: '
          '$normalizedNovelId',
        );
      }
      final normalizedSourceTitle = _trimToNull(sourceTitle);
      if (normalizedSourceTitle != null) {
        await txn.update(
          AppDatabase.worksTable,
          <String, Object?>{'title': normalizedSourceTitle},
          where:
              'work_id = ? AND content_type = ? '
              "AND (custom_title IS NULL OR TRIM(custom_title) = '')",
          whereArgs: <Object?>[normalizedNovelId, _contentType],
        );
      }
      await txn.update(
        AppDatabase.worksTable,
        <String, Object?>{'updated_at': now},
        where: 'work_id = ? AND content_type = ?',
        whereArgs: <Object?>[normalizedNovelId, _contentType],
      );
      await txn.delete(
        AppDatabase.novelEpisodeSyncStagingTable,
        where: 'run_id = ?',
        whereArgs: <Object?>[normalizedRunId],
      );
      final totalCount = Sqflite.firstIntValue(
        await txn.rawQuery(
          '''
          SELECT COUNT(*)
          FROM ${AppDatabase.workEpisodesTable}
          WHERE work_id = ? AND content_type = ?
          ''',
          <Object?>[normalizedNovelId, _contentType],
        ),
      );

      return NovelChapterSyncResult(
        mode: request.mode,
        fetchedPages: fetchedPages,
        insertedCount: insertedCount,
        updatedCount: updatedCount,
        totalCount: totalCount ?? 0,
        checkpoint: checkpoint,
      );
    });
  }

  /// 清理目录污染：同一源楼（source_tid + source_pid）同时存在「整帖一章」
  /// （episodeId 以 `:-1` 结尾）与「块切多章」两套表示时，只保留有正文的那一套；
  /// 没有正文的空壳行直接删除。
  ///
  /// 旧版本在「整页一起切章」和「单帖切块」之间来回切换时会产出两套
  /// episodeId，增量同步又把新 id 追加到末尾，于是 60 章的小说被拉成 100+
  /// 章、点进去还没有正文。这里在每次 promote 末尾（任何模式）用纯 SQL 做
  /// 一次收敛——不在 Dart 堆里拉 raw_html/plain_text，长目录也不会推高内存。
  Future<void> _pruneDuplicateAndEmptyEpisodes(
    Transaction txn,
    String novelId,
  ) async {
    const bodySql =
        "(TRIM(COALESCE(c.plain_text, '')) <> '' "
        "OR LOWER(COALESCE(c.raw_html, '')) LIKE '%<img%')";
    // 1) 无正文的空壳章节（没有正文行，或正文为空且无图片）。
    await txn.rawDelete(
      '''
      DELETE FROM ${AppDatabase.workEpisodesTable}
      WHERE work_id = ? AND content_type = ?
        AND episode_id NOT IN (
          SELECT e.episode_id
          FROM ${AppDatabase.workEpisodesTable} e
          JOIN ${AppDatabase.novelEpisodeContentTable} c
            ON c.episode_id = e.episode_id
          WHERE e.work_id = ? AND e.content_type = ? AND $bodySql
        )
      ''',
      <Object?>[novelId, _contentType, novelId, _contentType],
    );
    // 2) 同源楼的整帖一章行，若同楼已有带正文的块切章节，则整帖行是重复。
    await txn.rawDelete(
      '''
      DELETE FROM ${AppDatabase.workEpisodesTable}
      WHERE work_id = ? AND content_type = ?
        AND episode_id LIKE '%:-1'
        AND EXISTS (
          SELECT 1
          FROM ${AppDatabase.workEpisodesTable} b
          JOIN ${AppDatabase.novelEpisodeContentTable} c
            ON c.episode_id = b.episode_id
          WHERE b.work_id = ${AppDatabase.workEpisodesTable}.work_id
            AND b.content_type = ${AppDatabase.workEpisodesTable}.content_type
            AND b.source_tid = ${AppDatabase.workEpisodesTable}.source_tid
            AND b.source_pid = ${AppDatabase.workEpisodesTable}.source_pid
            AND b.episode_id NOT LIKE '%:-1'
            AND $bodySql
        )
      ''',
      <Object?>[novelId, _contentType],
    );
    // 3) 清掉已无章节引用的孤儿正文行。
    await txn.rawDelete(
      '''
      DELETE FROM ${AppDatabase.novelEpisodeContentTable}
      WHERE episode_id NOT IN (
        SELECT episode_id FROM ${AppDatabase.workEpisodesTable}
      )
      ''',
    );
  }

  @override
  Future<void> discardRun(String runId) async {
    final normalizedRunId = _requireText(runId, 'runId');
    final db = await _dbFuture;
    await db.delete(
      AppDatabase.novelEpisodeSyncStagingTable,
      where: 'run_id = ?',
      whereArgs: <Object?>[normalizedRunId],
    );
  }

  String _requireText(String value, String name) {
    final normalized = value.trim();
    if (normalized.isEmpty) {
      throw ArgumentError.value(value, name, 'must not be empty');
    }
    return normalized;
  }

  String? _trimToNull(String? value) {
    final normalized = value?.trim();
    return normalized == null || normalized.isEmpty ? null : normalized;
  }
}