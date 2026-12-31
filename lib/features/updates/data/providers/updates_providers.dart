import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:yuri300/features/thread/data/providers/forum_image_source_pipeline_provider.dart';
import 'package:yuri300/features/thread/data/providers/thread_repository_providers.dart';
import 'package:yuri300/features/thread/domain/services/forum_post_image_source_collector.dart';
import 'package:yuri300/features/updates/data/services/updates_cover_cache_store.dart';
import 'package:yuri300/features/updates/data/services/updates_thread_cover_service.dart';

/// Shared across tiles of the update feed; the service memoizes resolved
/// covers and deduplicates concurrent reads per tid.
///
/// Bound to the Discuz v4 JSON ingestion repository (the same production
/// path favorite detail fill uses): covers need only the first post, and the
/// JSON payload avoids a full HTML document download plus main-isolate parse
/// per scrolled row.
final updatesThreadCoverServiceProvider = Provider<UpdatesThreadCoverService>((
  ref,
) {
  return UpdatesThreadCoverService(
    repository: ref.watch(threadIngestionRepositoryProvider),
    imageCollector: ForumPostImageSourceCollector(
      imageSourcePipeline: ref.watch(forumImageSourcePipelineProvider),
    ),
    // Persist resolved cover URLs so a cold start shows cached covers instead
    // of re-resolving every visible row over the network.
    cacheStore: SharedPreferencesUpdatesCoverCacheStore(),
  );
});

/// First-post cover URL of one update thread. Auto-disposed so the
/// subscription dies with the tile; the service keeps the resolved value.
final updatesThreadCoverUrlProvider = FutureProvider.autoDispose
    .family<String?, String>((ref, tid) {
      return ref.watch(updatesThreadCoverServiceProvider).coverUrlFor(tid);
    });
