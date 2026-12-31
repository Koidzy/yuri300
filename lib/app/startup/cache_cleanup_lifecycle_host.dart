import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:yuri300/app/storage/storage_accounting_providers.dart';
import 'package:yuri300/features/cache/domain/models/cache_maintenance_models.dart';

/// Clears the managed cache whenever the app leaves the foreground.
///
/// The cache (images, page documents, parsed snapshots) is fully regenerable,
/// so dropping it on background/exit costs nothing but a re-fetch. Keeping
/// this host at the app root makes the cleanup independent of which page is
/// open, and matches the user's request to auto-clear a cache that can grow
/// to tens of megabytes once the app is no longer in use.
class CacheCleanupLifecycleHost extends ConsumerStatefulWidget {
  const CacheCleanupLifecycleHost({super.key, required this.child});

  final Widget child;

  @override
  ConsumerState<CacheCleanupLifecycleHost> createState() =>
      _CacheCleanupLifecycleHostState();
}

class _CacheCleanupLifecycleHostState
    extends ConsumerState<CacheCleanupLifecycleHost>
    with WidgetsBindingObserver {
  bool _cleanupRunning = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // paused/hidden cover "sent to background"; detached covers "exited".
    // inactive is an iOS interruption, not a real leave, so it is ignored.
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.detached) {
      _cleanupCache();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  void _cleanupCache() {
    if (_cleanupRunning || !mounted) return;
    _cleanupRunning = true;
    unawaited(() async {
      try {
        await ref
            .read(cacheMaintenanceServiceProvider)
            .clear(const CacheClearRequest(scope: CacheClearScope.defaultCache));
      } catch (_) {
        // Background cleanup is best effort and must never surface an error
        // or block the lifecycle transition.
      } finally {
        _cleanupRunning = false;
      }
    }());
  }

  @override
  Widget build(BuildContext context) => widget.child;
}