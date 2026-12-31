import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:yamibo_forum_client/yamibo_forum_client.dart';
import 'package:yamibo_forum_client/yamibo_forum_client_adapters.dart';
import 'package:yuri300/app/startup/message_attention_network_host_provider.dart';
import 'package:yuri300/core/config/app_config.dart';
import 'package:yuri300/core/network/yamibo_forum_client_host_adapters.dart';
import 'package:yuri300/core/network/yamibo_forum_home_cache_owner.dart';
import 'package:yuri300/core/network/yamibo_forum_source.dart';
import 'package:yuri300/core/network/yamibo_forum_source_cache.dart';
import 'package:yuri300/core/network/yamibo_forum_transport_providers.dart';
import 'package:yuri300/features/cache/data/providers/image_cache_providers.dart';

export 'yamibo_forum_transport_providers.dart';
export 'yamibo_forum_source.dart';

typedef Yuri300ThreadDetailHtmlDecoder =
    ThreadDetailData Function(
      String html, {
      required String fallbackTid,
      required int fallbackPage,
      String fallbackSubject,
    });

typedef Yuri300ThreadDetailApiDecoder =
    ThreadDetailData Function(
      Map<String, dynamic> variables, {
      required int page,
    });

Yuri300ThreadDetailHtmlDecoder createYuri300ThreadDetailHtmlDecoder() {
  final parser = ThreadDetailHtmlParser(
    siteOrigin: Uri.parse(AppConfig.siteBaseUrl),
  );
  return (
    html, {
    required fallbackTid,
    required fallbackPage,
    fallbackSubject = '',
  }) => parser.parse(
    html,
    fallbackTid: fallbackTid,
    fallbackPage: fallbackPage,
    fallbackSubject: fallbackSubject,
  );
}

Yuri300ThreadDetailApiDecoder createYuri300ThreadDetailApiDecoder() {
  const mapper = ThreadDetailApiMapper();
  return (variables, {required page}) =>
      mapper.mapVariables(variables, page: page);
}

final yamiboThreadDetailHtmlDecoderProvider =
    Provider<Yuri300ThreadDetailHtmlDecoder>((ref) {
      return createYuri300ThreadDetailHtmlDecoder();
    });

final yamiboThreadDetailApiDecoderProvider =
    Provider<Yuri300ThreadDetailApiDecoder>((ref) {
      return createYuri300ThreadDetailApiDecoder();
    });

/// Process-wide package facade. Yuri300 intentionally injects its shared host
/// transport so reads, commands, Cookie state, and WAF recovery stay on one
/// application-owned session path.
final yamiboForumClientProvider = Provider<YamiboForumClient>((ref) {
  final scope = ref.watch(yamiboForumSourceScopeProvider);
  return scope.profile.build(
    YamiboForumClientBuilder(
      config: ref.watch(yamiboForumClientConfigProvider),
      network: ref.watch(yamiboForumClientNetworkProvider),
      sessionStore: ref.watch(yamiboForumSessionStoreProvider),
      documentStore: ref.watch(yamiboForumDocumentStoreProvider),
      snapshotStore: ref.watch(yamiboForumSnapshotStoreProvider),
      cookieStore: ref.watch(yamiboForumCookieStoreProvider),
      stickerCatalogStore: ref.watch(yamiboForumStickerCatalogStoreProvider),
      messageAttentionObserver: ref.watch(messageAttentionNetworkHostProvider),
    ),
  );
});

final yamiboForumCookieStoreProvider = Provider<ForumCookieStore>((ref) {
  return Yuri300ForumCookieStoreAdapter(ref.watch(cookieStoreProvider));
});

final yamiboForumSessionStoreProvider = Provider<ForumSessionStore>((ref) {
  var scope = ref.watch(yamiboForumSourceScopeProvider);
  final runtime = ref.watch(yamiboForumSourceRuntimeProvider);
  final homeCacheOwners = ref.watch(yamiboForumHomeCacheOwnerStoreProvider);
  return Yuri300ForumSessionAdapter(
    ref.watch(yamiboSessionStoreProvider),
    isCurrent: () => scope.isCurrent,
    // Authentication can legitimately change identity during its own
    // preflight and confirmation. External identity changes still invalidate
    // this adapter; only its own successful mutation advances its owner.
    didMutate: () => scope = runtime.current,
    didConfirmIdentity: (identity) {
      final confirmedScope = scope;
      return homeCacheOwners.remember(
        accountId: identity.userId,
        isCurrent: () =>
            confirmedScope.isCurrent &&
            confirmedScope.accountId == identity.userId,
      );
    },
  );
});

final yamiboForumDocumentStoreProvider = Provider<ForumDocumentStore>((ref) {
  final scope = ref.watch(yamiboForumSourceScopeProvider);
  return Yuri300ScopedForumDocumentStore(
    Yuri300ForumDocumentStoreAdapter(
      ref.watch(documentCacheServiceProvider),
      isCurrent: () => scope.isCurrent,
    ),
    scope,
    homeCacheOwners: ref.watch(yamiboForumHomeCacheOwnerStoreProvider),
  );
});

final yamiboForumSnapshotStoreProvider = Provider<ForumSnapshotStore>((ref) {
  final scope = ref.watch(yamiboForumSourceScopeProvider);
  return Yuri300ScopedForumSnapshotStore(
    Yuri300ForumSnapshotStoreAdapter(
      ref.watch(parsedSnapshotCacheServiceProvider),
      isCurrent: () => scope.isCurrent,
    ),
    scope,
    homeCacheOwners: ref.watch(yamiboForumHomeCacheOwnerStoreProvider),
  );
});

final yamiboForumStickerCatalogStoreProvider =
    Provider<ForumStickerCatalogStore>((ref) {
      return const Yuri300ForumStickerCatalogStore();
    });
