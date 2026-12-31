import 'dart:async';

import 'package:yuri300/features/novel/domain/services/novel_sync_request_governor.dart';

// 350ms: halved from 700ms to cut the serial author-floor crawl wait that
// made opening a long novel take minutes. Still paced (300X proved the server
// tolerates unpaced directory loads), but aggressive enough to feel instant
// for the common single-thread case. Directory/tag chapters never hit this
// governor — they use the staggered pool — so this only paces the fallback.
const Duration novelSyncRequestGovernorCooldown = Duration(milliseconds: 350);

class DefaultNovelSyncRequestGovernor implements NovelSyncRequestGovernor {
  DefaultNovelSyncRequestGovernor({
    this.cooldown = novelSyncRequestGovernorCooldown,
    DateTime Function()? nowProvider,
    Future<void> Function(Duration duration)? delay,
  }) : _nowProvider = nowProvider ?? DateTime.now,
       _delay = delay ?? Future<void>.delayed;

  final Duration cooldown;
  final DateTime Function() _nowProvider;
  final Future<void> Function(Duration duration) _delay;

  Future<void> _tail = Future<void>.value();
  DateTime? _lastCompletedAt;

  @override
  Future<T> schedule<T>(Future<T> Function() request) {
    final completer = Completer<T>();
    final previousTail = _tail;
    late final Future<void> scheduled;
    scheduled = previousTail.then((_) async {
      final wait = _remainingCooldown();
      if (wait > Duration.zero) {
        await _delay(wait);
      }
      try {
        completer.complete(await request());
      } catch (error, stackTrace) {
        completer.completeError(error, stackTrace);
      } finally {
        _lastCompletedAt = _nowProvider();
      }
    });
    _tail = scheduled.catchError((_) {});
    return completer.future;
  }

  Duration _remainingCooldown() {
    final lastCompletedAt = _lastCompletedAt;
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
