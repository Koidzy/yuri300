import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:yuri300/core/network/yamibo_forum_transport_providers.dart';
import 'package:yuri300/features/comic/data/providers/comic_providers.dart';
import 'package:yuri300/features/comic/data/providers/comic_refresh_workflow_providers.dart';
import 'package:yuri300/features/comic/domain/models/comic_reader_exit_result.dart';
import 'package:yuri300/features/comic/data/providers/comic_parsing_providers.dart';
import 'package:yuri300/features/comic/data/providers/comic_episode_refresh_providers.dart';
import 'package:yuri300/features/comic/data/providers/comic_reader_service_providers.dart';
import 'package:yuri300/features/comic/presentation/adapters/comic_detail_adapter.dart';
import 'package:yuri300/features/comic/presentation/comic_reader_page.dart';
import 'package:yuri300/features/composer_shared/data/providers/composer_providers.dart';
import 'package:yuri300/features/favorites/data/use_cases/unfavorite_use_case_providers.dart';
import 'package:yuri300/features/history/data/providers/history_providers.dart';
import 'package:yuri300/features/history/presentation/mappers/library_detail_history_visit_mapper.dart';
import 'package:yuri300/features/library_shared/data/providers/library_state_providers.dart';
import 'package:yuri300/features/library_shared/data/providers/library_cover_providers.dart';
import 'package:yuri300/features/library_shared/domain/contracts/detail_module_adapter.dart';
import 'package:yuri300/features/library_shared/domain/models/library_models.dart';
import 'package:yuri300/features/library_shared/domain/services/library_shelf_refresh_bus.dart';
import 'package:yuri300/features/library_shared/presentation/pages/unified_detail_page.dart';
import 'package:yuri300/features/thread/data/providers/thread_favorite_providers.dart';
import 'package:yuri300/features/thread/presentation/thread_detail_page.dart';

// Keep the adapter owner stable across presentation-only parent rebuilds.
final _comicDetailAdapterProvider = Provider.autoDispose<ComicDetailAdapter>((
  ref,
) {
  return ComicDetailAdapter(
    ref.watch(comicRepositoryProvider),
    refreshService: ref.watch(comicEpisodeRefreshServiceProvider),
    searchQueue: ref.watch(comicSearchRefreshQueueServiceProvider),
    firstEpisodeCoverService: ref.watch(comicFirstEpisodeCoverServiceProvider),
    refreshOutcomeApplier: ref.watch(comicRefreshOutcomeApplierProvider),
    coverStore: ref.watch(libraryCoverStoreProvider),
    incrementalDiscovery: ref.watch(comicIncrementalEpisodeDiscoveryProvider),
    discoveryService: ref.watch(comicEpisodeDiscoveryServiceProvider),
    featureFlags: ref.watch(comicReaderFeatureFlagsProvider),
    titleAnalyzer: ref.watch(comicTitleAnalyzerProvider),
    // 惰性注入：动作执行时才解析 provider，避免测试/未用收藏的页面急切建库。
    unfavoriteWorkUseCaseFactory: () => ref.read(unfavoriteWorkUseCaseProvider),
    favoriteActionServiceFactory: () =>
        ref.read(threadFavoriteActionServiceProvider),
    stateRepository: ref.watch(libraryStateRepositoryProvider),
  );
});

/// 漫画详情页（Phase 4）：统一详情页薄壳接入。
class ComicDetailPage extends ConsumerWidget {
  const ComicDetailPage({
    super.key,
    required this.comicId,
    this.initialTitle,
    this.initialHasCover = false,
  });

  final String comicId;
  final String? initialTitle;
  final bool initialHasCover;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final historyRecorder = ref.watch(historyVisitRecorderProvider);
    final adapter = ref.watch(_comicDetailAdapterProvider);
    return UnifiedDetailPage(
      adapter: adapter,
      workId: comicId,
      initialTitle: initialTitle,
      initialHasCover: initialHasCover,
      shelfRefreshBus: ref.watch(libraryShelfRefreshBusProvider),
      imageReferer: ref.watch(forumImageRefererProvider),
      pickCoverImage: () async {
        // 用通用图片选择器选一张本地图作为自定义封面来源（仅取第一张）。
        final picked = await ref
            .read(composerImagePickerProvider)
            .pickImagesInOrder();
        if (picked.isEmpty) {
          return null;
        }
        final path = picked.first.path.trim();
        return path.isEmpty ? null : path;
      },
      onFirstContentPresented: (header, chapters) async {
        final draft = const LibraryDetailHistoryVisitMapper().map(
          module: LibraryModuleKey.comic,
          header: header,
          chapters: chapters,
        );
        await historyRecorder.record(draft);
      },
      onOpenReader: (context, target) async {
        var nextTarget = target;
        while (context.mounted) {
          final result = await Navigator.of(context).push<Object?>(
            MaterialPageRoute<Object?>(
              builder: (_) => ComicReaderPage(
                comicId: nextTarget.workId,
                episodeId: nextTarget.episodeId,
              ),
            ),
          );
          if (result is! ComicReaderExitResult ||
              !result.shouldOpenEpisode ||
              result.lastReadEpisodeId == nextTarget.episodeId) {
            break;
          }
          nextTarget = ReaderRouteTarget(
            workId: result.comicId,
            episodeId: result.lastReadEpisodeId,
          );
        }
      },
      onOpenThread: (context, target) async {
        await Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (_) => ThreadDetailPage(
              tid: target.tid,
              subject: target.subject ?? '',
              initialPage: target.initialPage,
              targetPid: target.targetPid,
            ),
          ),
        );
      },
    );
  }
}
