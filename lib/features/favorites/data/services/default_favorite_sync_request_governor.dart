import 'dart:async';

import 'package:yuri300/features/favorites/domain/services/favorite_sync_request_governor.dart';

/// Slot-based pacing governor.
///
/// Runs `poolSize` independent slot chains and assigns requests
/// round-robin, so up to [poolSize] governed requests are in flight at
/// once. Each request waits only for its own slot's previous request plus
/// the (small) per-slot [cooldown] — never for every other in-flight
/// request. See the constants' history note for why the old strict-serial
/// 700ms pacing was replaced.
class DefaultFavoriteSyncRequestGovernor
    implements FavoriteSyncRequestGovernor {
  DefaultFavoriteSyncRequestGovernor({
    this.cooldown = favoriteSyncGovernorCooldown,
    this.poolSize = favoriteSyncGovernorPoolSize,
    DateTime Function()? nowProvider,
    Future<void> Function(Duration duration)? delay,
  }) : _nowProvider = nowProvider ?? DateTime.now,
       _delay = delay ?? Future<void>.delayed;

  final Duration cooldown;
  final int poolSize;
  final DateTime Function() _nowProvider;
  final Future<void> Function(Duration duration) _delay;

  int get _slotCount => poolSize < 1 ? 1 : poolSize;

  late final List<Future<void>> _slotTails = List<Future<void>>.generate(
    _slotCount,
    (_) => Future<void>.value(),
  );
  late final List<DateTime?> _slotLastCompletedAt = List<DateTime?>.filled(
    _slotCount,
    null,
  );
  var _nextSlot = 0;

  @override
  Future<T> run<T>({
    required FavoriteSyncRequestKind kind,
    required Future<T> Function() action,
  }) {
    final slot = _nextSlot;
    _nextSlot = slot + 1 >= _slotCount ? 0 : slot + 1;
    final completer = Completer<T>();
    late final Future<void> scheduled;
    scheduled = _slotTails[slot].then((_) async {
      final wait = _remainingCooldown(slot);
      if (wait > Duration.zero) {
        await _delay(wait);
      }
      try {
        completer.complete(await action());
      } catch (error, stackTrace) {
        completer.completeError(error, stackTrace);
      } finally {
        _slotLastCompletedAt[slot] = _nowProvider();
      }
    });
    _slotTails[slot] = scheduled.catchError((_) {});
    return completer.future;
  }

  Duration _remainingCooldown(int slot) {
    final lastCompletedAt = _slotLastCompletedAt[slot];
    if (lastCompletedAt == null) {
      return Duration.zero;
    }
    final elapsed = _nowProvider().difference(lastCompletedAt);
    if (elapsed >= cooldown) {
      return Duration.zero;
    }
    return cooldown - elapsed;
  }
}