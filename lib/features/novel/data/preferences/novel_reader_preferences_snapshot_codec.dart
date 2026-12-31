import 'dart:convert';

import 'package:yuri300/features/fonts/fonts.dart';
import 'package:yuri300/features/novel/domain/models/novel_reader_preferences.dart';
import 'package:yuri300/features/novel/domain/models/novel_reader_spacing.dart';

final class NovelReaderPreferencesSnapshotCodec {
  const NovelReaderPreferencesSnapshotCodec();

  static const int schemaVersion = 1;
  static const NovelReaderFlowMode _legacyFlowModeFallback =
      NovelReaderFlowMode.vertical;
  static const double minimumFontSize = 10;
  // 字号上限；与 novel_reader_display_settings_sheet 字号滑块的 max 保持一致。
  static const double maximumFontSize = 50;
  static const double minimumLineHeight = 1.2;
  static const double maximumLineHeight = 2.4;

  String encode(NovelReaderPreferences preferences) {
    final normalized = normalize(preferences);
    return jsonEncode(<String, Object>{
      'schemaVersion': schemaVersion,
      'fontSize': normalized.fontSize,
      'lineHeight': normalized.lineHeight,
      'pagePadding': normalized.pagePadding,
      'pageEffect': normalized.pageEffect.name,
      'pageSpeed': normalized.pageSpeed.name,
      'fontFamily': normalized.fontFamily,
      'flowMode': normalized.flowMode.storageValue,
      'themePreset': normalized.themePreset.storageValue,
      'conversionMode': normalized.conversionMode.storageValue,
      'safeAreaEnabled': normalized.safeAreaEnabled,
    });
  }

  NovelReaderPreferences decode(String? source) {
    final defaults = NovelReaderPreferences.defaults();
    if (source == null || source.trim().isEmpty) {
      return defaults;
    }
    try {
      final decoded = jsonDecode(source);
      if (decoded is! Map<String, dynamic> ||
          decoded['schemaVersion'] != schemaVersion) {
        return defaults;
      }
      return defaults.copyWith(
        fontSize: _validDouble(
          decoded['fontSize'],
          min: minimumFontSize,
          max: maximumFontSize,
          fallback: defaults.fontSize,
        ),
        lineHeight: _validDouble(
          decoded['lineHeight'],
          min: minimumLineHeight,
          max: maximumLineHeight,
          fallback: defaults.lineHeight,
        ),
        fontFamily: _fontId(decoded['fontFamily']),
        pagePadding: _validDouble(
          decoded['pagePadding'],
          min: NovelReaderSpacing.minimumPagePadding,
          max: NovelReaderSpacing.maximumPagePadding,
          fallback: defaults.pagePadding,
        ),
        pageEffect: _enumValue(
          decoded['pageEffect'],
          NovelReaderPageEffect.values,
          defaults.pageEffect,
        ),
        // 翻页速度固定为“利落”，旧快照一律归一到 brisk。
        pageSpeed: NovelReaderPageSpeed.brisk,
        // A persisted schema-1 snapshot predates the new-reader default.
        // Preserve its former implicit vertical mode when this field is
        // absent or unknown instead of silently migrating an existing user.
        flowMode: _flowMode(decoded['flowMode'], _legacyFlowModeFallback),
        themePreset: _themePreset(decoded['themePreset'], defaults.themePreset),
        conversionMode: _conversionMode(
          decoded['conversionMode'],
          defaults.conversionMode,
        ),
        safeAreaEnabled: _validBool(
          decoded['safeAreaEnabled'],
          fallback: defaults.safeAreaEnabled,
        ),
      );
    } on FormatException {
      return defaults;
    }
  }

  NovelReaderPreferences normalize(NovelReaderPreferences preferences) {
    final defaults = NovelReaderPreferences.defaults();
    return defaults.copyWith(
      fontSize: _validDouble(
        preferences.fontSize,
        min: minimumFontSize,
        max: maximumFontSize,
        fallback: defaults.fontSize,
      ),
      lineHeight: _validDouble(
        preferences.lineHeight,
        min: minimumLineHeight,
        max: maximumLineHeight,
        fallback: defaults.lineHeight,
      ),
      fontFamily: _fontId(preferences.fontFamily),
      pagePadding: _validDouble(
        preferences.pagePadding,
        min: NovelReaderSpacing.minimumPagePadding,
        max: NovelReaderSpacing.maximumPagePadding,
        fallback: defaults.pagePadding,
      ),
      pageEffect: preferences.pageEffect,
      pageSpeed: NovelReaderPageSpeed.brisk,
      flowMode: preferences.flowMode,
      themePreset: preferences.themePreset,
      conversionMode: preferences.conversionMode,
      safeAreaEnabled: preferences.safeAreaEnabled,
    );
  }

  double _validDouble(
    Object? raw, {
    required double min,
    required double max,
    required double fallback,
  }) {
    final value = raw is num ? raw.toDouble() : null;
    if (value == null || !value.isFinite || value < min || value > max) {
      return fallback;
    }
    return value;
  }

  T _enumValue<T extends Enum>(Object? raw, List<T> values, T fallback) {
    for (final value in values) {
      if (value.name == raw) return value;
    }
    return fallback;
  }

  // 内置楷体（FZKaitiSC）随 pubspec 捆绑、由引擎自动注册，不是字体库导入 id；
  // isSelectable 原样放行，否则用户的 bundledKaiti 选择在保存/读取时被改写成
  // system，永远存不住。
  String _fontId(Object? raw) => raw is String &&
          FontIdentity.isSelectable(raw)
      ? raw
      : FontIdentity.system;

  bool _validBool(Object? raw, {required bool fallback}) {
    return raw is bool ? raw : fallback;
  }

  NovelReaderThemePreset _themePreset(
    Object? raw,
    NovelReaderThemePreset fallback,
  ) {
    if (raw is String) {
      for (final value in NovelReaderThemePreset.values) {
        if (value.storageValue == raw) {
          return value;
        }
      }
      if (raw == 'followSystem' || raw == 'follow_system' || raw == 'system') {
        return NovelReaderThemePreset.followApp;
      }
    }
    return fallback;
  }

  NovelReaderFlowMode _flowMode(Object? raw, NovelReaderFlowMode fallback) {
    if (raw is! String) {
      return fallback;
    }
    return NovelReaderFlowModeCodec.fromStorage(raw, fallback: fallback);
  }

  NovelReaderConversionMode _conversionMode(
    Object? raw,
    NovelReaderConversionMode fallback,
  ) {
    if (raw is String) {
      for (final value in NovelReaderConversionMode.values) {
        if (value.storageValue == raw) {
          return value;
        }
      }
    }
    return fallback;
  }
}
