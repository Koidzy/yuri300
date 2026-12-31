import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:yuri300/features/novel/application/novel_reading_mutation_barrier.dart';
import 'package:yuri300/features/novel/domain/repositories/novel_reading_state_repository.dart';
import 'package:yuri300/core/preferences/preferences_providers.dart';
import 'package:yuri300/core/persistence/app_database.dart';
import 'package:yuri300/features/library_shared/data/providers/library_state_providers.dart';
import 'package:yuri300/features/library_shared/domain/services/shelf_category_assign_use_case.dart';
import 'package:yuri300/features/library_shared/domain/services/library_shelf_refresh_bus.dart';
import 'package:yuri300/features/library_shared/domain/models/library_models.dart';
import 'package:yuri300/features/novel/data/repositories/local_novel_repository.dart';
import 'package:yuri300/features/novel/data/preferences/novel_interaction_preferences_legacy_source.dart';
import 'package:yuri300/features/novel/data/preferences/novel_reader_preferences_legacy_source.dart';
import 'package:yuri300/features/novel/data/preferences/shared_preferences_novel_interaction_preferences_repository.dart';
import 'package:yuri300/features/novel/data/preferences/shared_preferences_novel_reader_preferences_repository.dart';
import 'package:yuri300/features/novel/data/repositories/sqflite_novel_chapter_sync_repository.dart';
import 'package:yuri300/features/novel/data/repositories/sqflite_novel_source_metadata_repository.dart';
import 'package:yuri300/features/novel/data/repositories/sqflite_novel_source_state_repository.dart';
import 'package:yuri300/features/novel/data/services/default_novel_chapter_sync_service.dart';
import 'package:yuri300/features/novel/data/services/novel_pre_sync_scheduler.dart';
import 'package:yuri300/features/novel/data/services/default_novel_chapter_update_service.dart';
import 'package:yuri300/features/novel/data/services/default_novel_sync_request_governor.dart';
import 'package:yuri300/features/novel/data/services/default_novel_source_metadata_recovery_service.dart';
import 'package:yuri300/features/novel/data/services/novel_source_metadata_ingest_service.dart';
import 'package:yuri300/features/novel/data/services/novel_chapter_on_demand_fetch_service.dart';
import 'package:yuri300/features/novel/data/services/novel_external_chapter_gateway.dart';
import 'package:yuri300/features/novel/data/services/novel_source_metadata_recovery_gateway.dart';
import 'package:yuri300/features/novel/data/repositories/novel_repository.dart';
import 'package:yuri300/features/novel/data/use_cases/novel_shelf_category_assign_use_case_impl.dart';
import 'package:yuri300/features/novel/data/services/novel_thread_gateway.dart';
import 'package:yuri300/features/novel/data/services/thread_post_locator_novel_chapter_source_route_resolver.dart';
import 'package:yuri300/core/network/yamibo_forum_client_provider.dart';
import 'package:yuri300/features/novel/domain/services/novel_chapter_directory_planner.dart';
import 'package:yuri300/features/novel/domain/services/novel_chapter_sync_service.dart';
import 'package:yuri300/features/novel/domain/services/novel_episode_composer.dart';
import 'package:yuri300/features/novel/data/x300_pipeline/x300_novel_episode_composer.dart';
import 'package:yuri300/features/novel/domain/services/novel_chapter_on_demand_fetch_service.dart';
import 'package:yuri300/features/novel/domain/services/novel_external_chapter_gateway.dart';
import 'package:yuri300/features/novel/domain/services/novel_chapter_update_service.dart';
import 'package:yuri300/features/novel/domain/services/novel_first_post_catalog_extractor.dart';
import 'package:yuri300/features/novel/domain/services/novel_intro_section_extractor.dart';
import 'package:yuri300/features/novel/domain/services/novel_reader_document_parser.dart';
import 'package:yuri300/features/novel/domain/services/novel_reader_search_service.dart';
import 'package:content_title_core/content_title_core.dart';
import 'package:yuri300/features/novel/domain/repositories/novel_source_state_repository.dart';
import 'package:yuri300/features/novel/domain/repositories/novel_interaction_preferences_repository.dart';
import 'package:yuri300/features/novel/domain/repositories/novel_reader_preferences_repository.dart';
import 'package:yuri300/features/novel/domain/repositories/novel_source_metadata_repository.dart';
import 'package:yuri300/features/novel/domain/repositories/novel_chapter_sync_repository.dart';
import 'package:yuri300/features/novel/domain/services/novel_chapter_source_route_resolver.dart';
import 'package:yuri300/features/novel/domain/services/novel_source_metadata_parser.dart';
import 'package:yuri300/features/novel/domain/services/novel_source_metadata_recovery_service.dart';
import 'package:yuri300/features/novel/domain/services/novel_sync_request_governor.dart';
import 'package:yuri300/features/novel/presentation/services/novel_reader_bootstrap_service.dart';
import 'package:yuri300/features/novel/presentation/services/novel_reader_document_build_service.dart';
import 'package:yuri300/features/novel/presentation/services/novel_reader_html_preparation_service.dart';
import 'package:yuri300/features/novel/presentation/services/novel_html_chapter_render_preparer.dart';
import 'package:yuri300/features/reader_shared/domain/rich_text/text_conversion/html_text_node_conversion_service.dart';
import 'package:yuri300/features/reader_shared/domain/rich_text/text_conversion/plain_text_batch_conversion_service.dart';
import 'package:yuri300/features/novel/presentation/services/novel_reader_progress_committer.dart';
import 'package:yuri300/features/novel/presentation/adapters/novel_source_reading_adapter.dart';
import 'package:yuri300/features/novel/presentation/services/novel_source_thread_route_launcher.dart';
import 'package:yuri300/features/novel/presentation/services/novel_reader_supplemental_hydration_service.dart';
import 'package:yuri300/features/thread/data/providers/forum_image_source_pipeline_provider.dart';
import 'package:yuri300/features/thread/domain/services/forum_post_image_source_collector.dart';
import 'package:yuri300/features/thread/data/providers/thread_repository_providers.dart';

final novelTitleSanitizerProvider = Provider<NovelTitleSanitizer>((ref) {
  return const DefaultNovelTitleSanitizer();
});

final novelFirstPostCatalogExtractorProvider =
    Provider<NovelFirstPostCatalogExtractor>((ref) {
      return const NovelFirstPostCatalogExtractor();
    });

final novelSourceMetadataParserProvider = Provider<NovelSourceMetadataParser>((
  ref,
) {
  return DefaultNovelSourceMetadataParser(
    catalogExtractor: ref.watch(novelFirstPostCatalogExtractorProvider),
    introExtractor: ref.watch(novelIntroSectionExtractorProvider),
    imageSourceCollector: ForumPostImageSourceCollector(
      imageSourcePipeline: ref.watch(forumImageSourcePipelineProvider),
    ),
  );
});

final novelSourceMetadataRepositoryProvider =
    Provider<NovelSourceMetadataRepository>((ref) {
      return SqfliteNovelSourceMetadataRepository(
        AppDatabase.open(),
        titleSanitizer: ref.watch(novelTitleSanitizerProvider),
      );
    });

final novelSourceMetadataIngestServiceProvider =
    Provider<NovelSourceMetadataIngestService>((ref) {
      return DefaultNovelSourceMetadataIngestService(
        parser: ref.watch(novelSourceMetadataParserProvider),
        repository: ref.watch(novelSourceMetadataRepositoryProvider),
      );
    });

final novelSourceStateRepositoryProvider = Provider<NovelSourceStateRepository>(
  (ref) {
    return SqfliteNovelSourceStateRepository(AppDatabase.open());
  },
);

final novelSyncRequestGovernorProvider = Provider<NovelSyncRequestGovernor>((
  ref,
) {
  return DefaultNovelSyncRequestGovernor();
});

final novelReaderPreferencesLegacySourceProvider =
    Provider<NovelReaderPreferencesLegacySource>((ref) {
      return SqliteNovelReaderPreferencesLegacySource(() => AppDatabase.open());
    });

final novelReaderPreferencesRepositoryProvider =
    Provider<NovelReaderPreferencesRepository>((ref) {
      return SharedPreferencesNovelReaderPreferencesRepository(
        preferencesStore: ref.watch(preferencesStoreProvider),
        legacySource: ref.watch(novelReaderPreferencesLegacySourceProvider),
      );
    });

final novelInteractionPreferencesLegacySourceProvider =
    Provider<NovelInteractionPreferencesLegacySource>((ref) {
      return SqliteNovelInteractionPreferencesLegacySource(
        () => AppDatabase.open(),
      );
    });

final novelInteractionPreferencesRepositoryProvider =
    Provider<NovelInteractionPreferencesRepository>((ref) {
      return SharedPreferencesNovelInteractionPreferencesRepository(
        preferencesStore: ref.watch(preferencesStoreProvider),
        legacySource: ref.watch(
          novelInteractionPreferencesLegacySourceProvider,
        ),
      );
    });

final novelChapterSourceRouteResolverProvider =
    Provider<NovelChapterSourceRouteResolver>((ref) {
      return ThreadPostLocatorNovelChapterSourceRouteResolver(
        locator: ref.watch(threadPostLocatorProvider),
      );
    });

final novelChapterSyncRepositoryProvider = Provider<NovelChapterSyncRepository>(
  (ref) {
    return SqfliteNovelChapterSyncRepository(AppDatabase.open());
  },
);

final novelSourceMetadataRecoveryServiceProvider =
    Provider<NovelSourceMetadataRecoveryService>((ref) {
      return DefaultNovelSourceMetadataRecoveryService(
        database: AppDatabase.open(),
        gateway: ref.watch(novelSourceMetadataRecoveryGatewayProvider),
        parser: ref.watch(novelSourceMetadataParserProvider),
        repository: ref.watch(novelSourceMetadataRepositoryProvider),
      );
    });

final novelChapterDirectoryPlannerProvider =
    Provider<NovelChapterDirectoryPlanner>((ref) {
      return const NovelChapterDirectoryPlanner();
    });

final novelEpisodeComposerProvider = Provider<NovelEpisodeComposer>((ref) {
  // 300X 解析链：ThreadPost -> SourcePost -> 300X 切章 -> 300X 正文提取 ->
  // NovelEpisodeDraft。OP 判定、可读帖门槛、实质引用、权限壳拒绝全是 300X
  // 原判据，uid 不参与。
  return const X300NovelEpisodeComposer();
});

final novelExternalChapterGatewayProvider =
    Provider<NovelExternalChapterGateway>((ref) {
      final client = ref.watch(yamiboForumClientProvider);
      return ClientNovelExternalChapterGateway(
        client,
        // Null-safe: sources without tag directory support simply expand no
        // tag references and keep the inline-link evidence.
        client.forumTagDirectory,
      );
    });

final novelChapterSyncServiceProvider = Provider<NovelChapterSyncService>((
  ref,
) {
  final service = DefaultNovelChapterSyncService(
    threadGateway: ref.watch(novelThreadGatewayProvider),
    governor: ref.watch(novelSyncRequestGovernorProvider),
    episodeComposer: ref.watch(novelEpisodeComposerProvider),
    directoryPlanner: ref.watch(novelChapterDirectoryPlannerProvider),
    externalChapterGateway: ref.watch(novelExternalChapterGatewayProvider),
    titleSanitizer: ref.watch(novelTitleSanitizerProvider),
    repository: ref.watch(novelChapterSyncRepositoryProvider),
    sourceStateRepository: ref.watch(novelSourceStateRepositoryProvider),
    shelfRefreshBus: ref.watch(libraryShelfRefreshBusProvider),
  );
  ref.onDispose(service.dispose);
  return service;
});

/// Singleton background pre-sync queue. Shelves (favorites, updates) enqueue
/// the works they display so chapters hydrate before the user taps in. Strictly
/// serial, deduplicated, and owned by the app lifetime — a finished shelf page
/// never cancels a run it started.
final novelPreSyncSchedulerProvider = Provider<NovelPreSyncScheduler>((ref) {
  final scheduler = NovelPreSyncScheduler(
    syncServiceResolver: () => ref.read(novelChapterSyncServiceProvider),
    sourceStateResolver: () => ref.read(novelSourceStateRepositoryProvider),
    repositoryResolver: () => ref.read(novelRepositoryProvider),
    metadataRecoveryResolver: () =>
        ref.read(novelSourceMetadataRecoveryServiceProvider),
  );
  ref.onDispose(scheduler.dispose);
  return scheduler;
});

final novelIntroSectionExtractorProvider = Provider<NovelIntroSectionExtractor>(
  (ref) {
    return const DefaultNovelIntroSectionExtractor();
  },
);

final novelReaderDocumentParserProvider = Provider<NovelReaderDocumentParser>((
  ref,
) {
  return const DiscuzNovelReaderDocumentParser();
});

final novelReaderSearchServiceProvider = Provider<NovelReaderSearchService>((
  ref,
) {
  return const NovelReaderSearchService();
});

final novelReaderDocumentBuildServiceProvider =
    Provider<NovelReaderDocumentBuildService>((ref) {
      return AdaptiveNovelReaderDocumentBuildService(
        parser: ref.watch(novelReaderDocumentParserProvider),
        htmlConversionService: ref.watch(htmlTextNodeConversionServiceProvider),
        paragraphConversionService: ref.watch(
          plainTextBatchConversionServiceProvider,
        ),
      );
    });

final novelReaderHtmlPreparationServiceProvider =
    Provider<NovelReaderHtmlPreparationService>((ref) {
      return DefaultNovelReaderHtmlPreparationService(
        preparer: NovelHtmlChapterRenderPreparer(
          conversionService: ref.watch(htmlTextNodeConversionServiceProvider),
        ),
      );
    });

final novelReaderSupplementalHydrationServiceProvider =
    Provider<NovelReaderSupplementalHydrationService>((ref) {
      return DefaultNovelReaderSupplementalHydrationService(
        repository: ref.watch(novelRepositoryProvider),
      );
    });

final novelChapterContentWriterProvider = Provider<NovelChapterContentWriter?>((
  ref,
) {
  final repository = ref.watch(novelRepositoryProvider);
  return repository is NovelChapterContentWriter
      ? repository as NovelChapterContentWriter
      : null;
});

final novelChapterOnDemandFetchServiceProvider =
    Provider<NovelChapterOnDemandFetchService>((ref) {
      return DefaultNovelChapterOnDemandFetchService(
        gateway: ref.watch(novelExternalChapterGatewayProvider),
        episodeComposer: ref.watch(novelEpisodeComposerProvider),
        contentWriter: ref.watch(novelChapterContentWriterProvider),
      );
    });

final novelReaderBootstrapServiceProvider =
    Provider<NovelReaderBootstrapService>((ref) {
      return DefaultNovelReaderBootstrapService(
        repository: ref.watch(novelRepositoryProvider),
        preferencesRepository: ref.watch(
          novelReaderPreferencesRepositoryProvider,
        ),
        documentBuildService: ref.watch(
          novelReaderDocumentBuildServiceProvider,
        ),
        onDemandFetchService: ref.watch(
          novelChapterOnDemandFetchServiceProvider,
        ),
      );
    });

final novelReaderProgressCommitterProvider =
    Provider<NovelReaderProgressCommitter>((ref) {
      final committer = DefaultNovelReaderProgressCommitter(
        repository: ref.watch(novelRepositoryProvider),
        readingStateRepository: ref.watch(novelReadingStateRepositoryProvider),
      );
      ref.onDispose(committer.cancel);
      return committer;
    });

final novelRepositoryProvider = Provider<NovelRepository>((ref) {
  return LocalNovelRepository(
    AppDatabase.open(),
    stateRepository: ref.watch(libraryStateRepositoryProvider),
  );
});

final novelReadingStateRepositoryProvider =
    Provider<NovelReadingStateRepository?>((ref) {
      final repository = ref.watch(novelRepositoryProvider);
      return repository is NovelReadingStateRepository
          ? repository as NovelReadingStateRepository
          : null;
    });

final novelReadingMutationBarrierProvider =
    Provider<NovelReadingMutationBarrier>(
      (ref) => NovelReadingMutationBarrier(),
    );

final novelSourceReadingAdapterFactoryProvider =
    Provider<NovelSourceReadingAdapterFactory?>((ref) {
      final repository = ref.watch(novelReadingStateRepositoryProvider);
      final committer = ref.watch(novelReaderProgressCommitterProvider);
      if (repository == null ||
          committer is! ScopedNovelReaderProgressCommitter) {
        return null;
      }
      final barrier = ref.watch(novelReadingMutationBarrierProvider);
      final bus = ref.watch(libraryShelfRefreshBusProvider);
      return (context) => NovelSourceReadingAdapter(
        context: context,
        readingStateRepository: repository,
        committer: committer as ScopedNovelReaderProgressCommitter,
        mutationBarrier: barrier,
        onCommitted: () => bus.notify(
          modules: {LibraryModuleKey.novel},
          reason: 'novel_source_reading_progress',
          source: LibraryMutationSource.novelRefresh,
          workId: context.novelId,
        ),
      );
    });

final novelChapterUpdateServiceProvider = Provider<NovelChapterUpdateService>((
  ref,
) {
  return DefaultNovelChapterUpdateService(
    repository: ref.watch(novelRepositoryProvider),
    sourceStateRepository: ref.watch(novelSourceStateRepositoryProvider),
    syncService: ref.watch(novelChapterSyncServiceProvider),
    metadataRecoveryService: ref.watch(
      novelSourceMetadataRecoveryServiceProvider,
    ),
  );
});

final novelShelfCategoryAssignUseCaseProvider =
    Provider<ShelfCategoryAssignUseCase>((ref) {
      return DefaultNovelShelfCategoryAssignUseCase(
        repository: ref.watch(novelRepositoryProvider),
      );
    });

final novelCoverCacheWriterProvider = Provider<NovelCoverCacheWriter?>((ref) {
  final repository = ref.watch(novelRepositoryProvider);
  return repository is NovelCoverCacheWriter
      ? repository as NovelCoverCacheWriter
      : null;
});
