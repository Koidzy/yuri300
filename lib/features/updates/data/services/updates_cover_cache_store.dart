import 'package:shared_preferences/shared_preferences.dart';
import 'package:yuri300/core/preferences/preference_key.dart';
import 'package:yuri300/core/preferences/preferences_store.dart';

/// Minimal string KV storage behind the update-feed cover URL cache.
///
/// Deliberately narrower than [PreferencesStore]: the cache only needs one
/// blob read and one blob write, and keeping the seam this small lets tests
/// inject a fake without mocking SharedPreferences platform channels.
abstract interface class UpdatesCoverCacheStore {
  Future<String?> readString(String key);

  Future<void> writeString(String key, String value);
}

/// Preference key holding the serialized cover URL cache. Versioned so a
/// future format change can start clean instead of migrating.
const PreferenceKey<String> updatesCoverCacheKey = PreferenceKey<String>(
  'updates.cover_url_cache.v1',
);

/// [UpdatesCoverCacheStore] backed by SharedPreferences.
///
/// The map is regenerable feed metadata (a cold miss simply re-resolves over
/// the network), which keeps this on the preference store rather than SQLite;
/// the volume is one short entry per resolved thread, well inside a single
/// string preference.
final class SharedPreferencesUpdatesCoverCacheStore
    implements UpdatesCoverCacheStore {
  SharedPreferencesUpdatesCoverCacheStore({SharedPreferencesLoader? loader})
    : _loader = loader ?? SharedPreferences.getInstance;

  final SharedPreferencesLoader _loader;
  late final Future<SharedPreferences> _preferences = _loader();

  @override
  Future<String?> readString(String key) async =>
      (await _preferences).getString(key);

  @override
  Future<void> writeString(String key, String value) async {
    final preferences = await _preferences;
    final saved = await preferences.setString(key, value);
    if (!saved) {
      throw StateError('Failed to write preference $key');
    }
  }
}
