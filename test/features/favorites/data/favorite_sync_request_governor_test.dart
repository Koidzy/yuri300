import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:yuri300/features/favorites/domain/services/favorite_sync_request_governor.dart';
import 'package:yuri300/features/favorites/data/services/default_favorite_sync_request_governor.dart';

void main() {
  test('default favorite sync pacing is the 300X-proven pool shape', () {
    expect(favoriteSyncGovernorCooldown, const Duration(milliseconds: 150));
    expect(favoriteSyncGovernorPoolSize, 3);
    // Default governor (used by the provider) inherits the pool pacing.
    expect(
      DefaultFavoriteSyncRequestGovernor().cooldown,
      const Duration(milliseconds: 150),
    );
    expect(DefaultFavoriteSyncRequestGovernor().poolSize, 3);
  });

  test('single-slot governor runs requests strictly serially', () async {
    final governor = DefaultFavoriteSyncRequestGovernor(
      cooldown: Duration.zero,
      poolSize: 1,
    );
    final events = <String>[];
    final firstGate = Completer<void>();

    final first = governor.run<void>(
      kind: FavoriteSyncRequestKind.favoriteListPage,
      action: () async {
        events.add('first-start');
        await firstGate.future;
        events.add('first-end');
      },
    );
    final second = governor.run<void>(
      kind: FavoriteSyncRequestKind.comicCatalogHtml,
      action: () async {
        events.add('second-start');
        events.add('second-end');
      },
    );

    await Future<void>.delayed(Duration.zero);
    expect(events, <String>['first-start']);

    firstGate.complete();
    await Future.wait(<Future<void>>[first, second]);

    expect(events, <String>[
      'first-start',
      'first-end',
      'second-start',
      'second-end',
    ]);
  });

  test('governor waits its slot cooldown after each governed request', () async {
    var now = DateTime(2026, 6, 14, 12, 0, 0);
    final waits = <Duration>[];
    final governor = DefaultFavoriteSyncRequestGovernor(
      cooldown: const Duration(seconds: 1),
      poolSize: 1,
      nowProvider: () => now,
      delay: (duration) async {
        waits.add(duration);
        now = now.add(duration);
      },
    );

    await governor.run<void>(
      kind: FavoriteSyncRequestKind.favoriteListPage,
      action: () async {},
    );
    now = now.add(const Duration(milliseconds: 250));
    await governor.run<void>(
      kind: FavoriteSyncRequestKind.novelEpisodePage,
      action: () async {},
    );

    expect(waits, <Duration>[const Duration(milliseconds: 750)]);
  });

  test('pooled governor keeps poolSize requests in flight at once', () async {
    final governor = DefaultFavoriteSyncRequestGovernor(
      cooldown: Duration.zero,
      poolSize: 3,
    );
    var inFlight = 0;
    var maxInFlight = 0;
    final gates = List<Completer<void>>.generate(
      3,
      (_) => Completer<void>(),
    );
    final futures = <Future<void>>[];
    for (var index = 0; index < 3; index++) {
      futures.add(
        governor.run<void>(
          kind: FavoriteSyncRequestKind.favoriteThreadDetail,
          action: () async {
            inFlight++;
            maxInFlight = inFlight > maxInFlight ? inFlight : maxInFlight;
            await gates[index].future;
            inFlight--;
          },
        ),
      );
    }

    await Future<void>.delayed(Duration.zero);
    expect(maxInFlight, 3);
    for (final gate in gates) {
      gate.complete();
    }
    await Future.wait(futures);
    expect(maxInFlight, 3);
  });
}
