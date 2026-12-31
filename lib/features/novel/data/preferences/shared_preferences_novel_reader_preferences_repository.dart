import 'package:yuri300/core/preferences/preference_keys.dart';
import 'package:yuri300/core/preferences/preferences_store.dart';
import 'package:yuri300/features/novel/data/preferences/novel_reader_preferences_legacy_source.dart';
import 'package:yuri300/features/novel/data/preferences/novel_reader_preferences_snapshot_codec.dart';
import 'package:yuri300/features/novel/domain/models/novel_reader_preferences.dart';
import 'package:yuri300/features/novel/domain/repositories/novel_reader_preferences_repository.dart';

final class SharedPreferencesNovelReaderPreferencesRepository
    implements NovelReaderPreferencesRepository {
  SharedPreferencesNovelReaderPreferencesRepository({
    required PreferencesStore preferencesStore,
    required NovelReaderPreferencesLegacySource legacySource,
    NovelReaderPreferencesSnapshotCodec codec =
        const NovelReaderPreferencesSnapshotCodec(),
  }) : _preferencesStore = preferencesStore,
       _legacySource = legacySource,
       _codec = codec;

  static const int migrationVersion = 1;

  /// 旧默认字号（2026-12 之前）。老用户快照里持久化的仍是这个值，需要一次性
  /// 迁移到新默认（10）。用户手动调过字号时值不等于这些旧默认，不受影响。
  static const double _legacyDefaultFontSize = 18.5;

  /// 上一版临时默认字号（2026-12-15 曾按 18.5 的 70% 设为 12.95）。已装过该版
  /// 的用户快照里可能停在这个值，同样需要一次性迁移到新默认。
  static const double _previousDefaultFontSize = 12.95;

  final PreferencesStore _preferencesStore;
  final NovelReaderPreferencesLegacySource _legacySource;
  final NovelReaderPreferencesSnapshotCodec _codec;

  @override
  Future<NovelReaderPreferences> load() async {
    if (await _preferencesStore.contains(
      PreferenceKeys.novelReaderSnapshotV1,
    )) {
      final decoded = _codec.decode(
        await _preferencesStore.read(PreferenceKeys.novelReaderSnapshotV1),
      );
      // 一次性字号迁移：旧默认 18.5 / 12.95 → 新默认（10）。迁移结果写回，
      // 下次加载时 fontSize 已不等于旧值，不会再触发。
      if (decoded.fontSize == _legacyDefaultFontSize ||
          decoded.fontSize == _previousDefaultFontSize) {
        final migrated = decoded.copyWith(
          fontSize: NovelReaderPreferences.defaults().fontSize,
        );
        await _write(migrated);
        return migrated;
      }
      return decoded;
    }

    final completedVersion =
        await _preferencesStore.read(
          PreferenceKeys.novelReaderMigrationVersion,
        ) ??
        0;
    if (completedVersion >= migrationVersion) {
      return NovelReaderPreferences.defaults();
    }

    NovelReaderPreferences? legacy;
    try {
      legacy = await _legacySource.load();
    } catch (_) {
      legacy = null;
    }
    final migrated = _codec.normalize(
      legacy ?? NovelReaderPreferences.defaults(),
    );
    await _write(migrated);
    return migrated;
  }

  @override
  Future<void> save(NovelReaderPreferences preferences) async {
    await _write(_codec.normalize(preferences));
  }

  Future<void> _write(NovelReaderPreferences preferences) async {
    await _preferencesStore.write(
      PreferenceKeys.novelReaderSnapshotV1,
      _codec.encode(preferences),
    );
    await _preferencesStore.write(
      PreferenceKeys.novelReaderMigrationVersion,
      migrationVersion,
    );
  }
}
