import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:yuri300/app/localization/app_locale_resolution.dart';
import 'package:yuri300/app/settings/app_appearance_controller.dart';
import 'package:yuri300/app/settings/app_appearance_settings.dart';
import 'package:yuri300/app/settings/app_ui_style_controller.dart';
import 'package:yuri300/app/startup/app_bootstrap.dart';
import 'package:yuri300/app/theme/app_theme_family.dart';
import 'package:yuri300/app/theme/app_theme_palette.dart';
import 'package:yuri300/app/yuri300_app.dart';
import 'package:yuri300/core/preferences/preference_key.dart';
import 'package:yuri300/core/preferences/preference_keys.dart';
import 'package:yuri300/core/preferences/preferences_providers.dart';
import 'package:yuri300/core/preferences/preferences_store.dart';

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('bootstrap mounts the hardcoded default appearance and leaves the store untouched', (
    tester,
  ) async {
    final store = _Store(_savedAppearance());
    final frames = <_AppearanceFrame>[];
    ProviderContainer? mountedContainer;
    final app = await bootstrapApplication(
      preferencesStore: store,
      child: _app(
        frames,
        onContainer: (container) => mountedContainer = container,
      ),
    );

    // 外观已写死（月白 + 跟随系统 + 简体中文），UI 风格写死为 glassStandard：
    // bootstrap 不再读取任何偏好，历史保存值被无视；store 只被容器接线。
    expect(store.reads, isEmpty);
    expect(store.writes, isEmpty);
    await tester.pumpWidget(app);
    final materialApp = tester.widget<MaterialApp>(find.byType(MaterialApp));
    expect(materialApp.themeMode, ThemeMode.system);
    expect(materialApp.locale, appSimplifiedLocale);
    await tester.pumpAndSettle();

    expect(frames, isNotEmpty);
    for (final frame in frames) {
      expect(frame.brightness, Brightness.light);
      expect(
        frame.scaffoldColor,
        AppThemePalette.resolve(
          AppThemeFamily.moonWhite,
          Brightness.light,
        ).scaffoldBackground,
      );
      expect(frame.locale, appSimplifiedLocale);
    }
    expect(mountedContainer!.read(preferencesStoreProvider), same(store));
    expect(
      mountedContainer!.read(appUiStyleControllerProvider).value,
      AppUiStyle.glassStandard,
    );
    expect(
      mountedContainer!.read(appAppearanceControllerProvider).hasValue,
      isTrue,
    );
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('appearance setters stay in memory: reload returns the hardcoded defaults', (
    tester,
  ) async {
    final store = _Store(_savedAppearance());
    ProviderContainer? container;
    final frames = <_AppearanceFrame>[];
    final app = await bootstrapApplication(
      preferencesStore: store,
      child: _app(frames, onContainer: (value) => container = value),
    );
    await tester.pumpWidget(app);
    await tester.pumpAndSettle();
    final repository = container!.read(appAppearanceSettingsRepositoryProvider);
    final controller = container!.read(
      appAppearanceControllerProvider.notifier,
    );

    await controller.setThemeFamily(AppThemeFamily.plumPurple);
    await controller.setBrightnessPreference(AppBrightnessPreference.light);
    await controller.setLanguagePreference(AppLanguage.simplifiedChinese);
    // 外观已写死：setter 只改内存态，repository.save 是空操作；
    // invalidate 控制器后重新加载，拿回的仍是写死的默认设置。
    container!.invalidate(appAppearanceControllerProvider);
    final loaded = await container!.read(
      appAppearanceControllerProvider.future,
    );
    await tester.pumpAndSettle();

    expect(loaded.themeFamily, AppThemeFamily.moonWhite);
    expect(loaded.brightnessPreference, AppBrightnessPreference.system);
    expect(loaded.languagePreference, AppLanguage.simplifiedChinese);
    expect(
      container!.read(appAppearanceSettingsRepositoryProvider),
      same(repository),
    );
    expect(container!.read(preferencesStoreProvider), same(store));
    expect(store.writes, isEmpty);
    expect(store.values, _savedAppearance());
    expect(
      frames.last.scaffoldColor,
      AppThemePalette.resolve(
        AppThemeFamily.moonWhite,
        Brightness.light,
      ).scaffoldBackground,
    );
    expect(frames.last.locale, appSimplifiedLocale);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  for (final brightness in Brightness.values) {
    testWidgets(
      'system appearance uses the initial $brightness platform frame',
      (tester) async {
        tester.platformDispatcher.platformBrightnessTestValue = brightness;
        addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
        final store = _Store({
          ..._savedAppearance(),
          PreferenceKeys.appThemePreference.name: 'system',
        });
        final frames = <_AppearanceFrame>[];
        final app = await bootstrapApplication(
          preferencesStore: store,
          child: _app(frames),
        );
        await tester.pumpWidget(app);
        expect(
          tester.widget<MaterialApp>(find.byType(MaterialApp)).themeMode,
          ThemeMode.system,
        );
        await tester.pumpAndSettle();

        expect(frames, isNotEmpty);
        expect(frames.first.brightness, brightness);
        expect(
          frames.first.scaffoldColor,
          AppThemePalette.resolve(
            AppThemeFamily.moonWhite,
            brightness,
          ).scaffoldBackground,
        );
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }

  testWidgets('an empty store starts with defaults without writing them', (
    tester,
  ) async {
    final store = _Store({});
    final frames = <_AppearanceFrame>[];
    final app = await bootstrapApplication(
      preferencesStore: store,
      child: _app(frames),
    );
    await tester.pumpWidget(app);
    await tester.pumpAndSettle();

    expect(frames.first.brightness, Brightness.light);
    expect(
      frames.first.scaffoldColor,
      AppThemePalette.resolve(
        AppThemeFamily.moonWhite,
        Brightness.light,
      ).scaffoldBackground,
    );
    expect(store.writes, isEmpty);
    expect(store.values, isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('bootstrap mounts the default app even with a fail-read store', (
    tester,
  ) async {
    // 外观已写死：bootstrap 不再读取偏好，failReads 不会被触发；
    // 即便存储配置为读失败，挂载照常完成并落在写死的默认设置（system 亮度）。
    final store = _Store({})..failReads = true;
    final frames = <_AppearanceFrame>[];
    final app = await bootstrapApplication(
      preferencesStore: store,
      child: _app(frames),
    );
    await tester.pumpWidget(app);
    await tester.pumpAndSettle();

    expect(
      tester.widget<MaterialApp>(find.byType(MaterialApp)).themeMode,
      ThemeMode.system,
    );
    expect(frames, isNotEmpty);
    expect(frames.first.brightness, Brightness.light);
    expect(store.writes, isEmpty);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('replacing or unmounting the app releases its provider owner', (
    tester,
  ) async {
    var disposed = 0;
    final lifetime = Provider<Object>((ref) {
      ref.onDispose(() => disposed++);
      return Object();
    });
    final containers = <ProviderContainer>[];
    Widget child() => Consumer(
      builder: (context, ref, _) {
        ref.watch(lifetime);
        final container = ProviderScope.containerOf(context);
        if (!containers.contains(container)) containers.add(container);
        return const SizedBox.shrink();
      },
    );
    final first = await bootstrapApplication(
      preferencesStore: _Store(_savedAppearance()),
      child: child(),
    );
    await tester.pumpWidget(first);
    expect(disposed, 0);

    final second = await bootstrapApplication(
      preferencesStore: _Store({}),
      child: child(),
    );
    await tester.pumpWidget(second);
    expect(containers, hasLength(2));
    expect(disposed, 1);
    expect(
      () => containers.first.read(preferencesStoreProvider),
      throwsStateError,
    );
    await tester.pumpWidget(const SizedBox.shrink());
    expect(disposed, 2);
    expect(
      () => containers.last.read(preferencesStoreProvider),
      throwsStateError,
    );
  });
}

Map<String, Object> _savedAppearance() => {
  PreferenceKeys.appThemeFamily.name: 'moonWhite',
  PreferenceKeys.appThemePreference.name: 'dark',
  PreferenceKeys.appLanguagePreference.name: 'traditionalChinese',
  PreferenceKeys.appUiStyle.name: 'glassStandard',
};

Widget _app(
  List<_AppearanceFrame> frames, {
  ValueChanged<ProviderContainer>? onContainer,
}) => Yuri300App(
  home: Builder(
    builder: (context) {
      onContainer?.call(ProviderScope.containerOf(context));
      frames.add(
        _AppearanceFrame(
          brightness: Theme.of(context).brightness,
          scaffoldColor: Theme.of(context).scaffoldBackgroundColor,
          locale: Localizations.localeOf(context),
        ),
      );
      return const Scaffold();
    },
  ),
);

final class _AppearanceFrame {
  const _AppearanceFrame({
    required this.brightness,
    required this.scaffoldColor,
    required this.locale,
  });

  final Brightness brightness;
  final Color scaffoldColor;
  final Locale locale;
}

final class _Store implements PreferencesStore {
  _Store(Map<String, Object> values) : values = Map.of(values);

  final Map<String, Object> values;
  final reads = <String>[];
  final writes = <String>[];
  Future<void>? readBarrier;
  bool failReads = false;

  @override
  Future<T?> read<T extends Object>(PreferenceKey<T> key) async {
    reads.add(key.name);
    await readBarrier;
    if (failReads) throw StateError('appearance storage unavailable');
    final value = values[key.name];
    return value is T ? value : null;
  }

  @override
  Future<bool> contains<T extends Object>(PreferenceKey<T> key) async =>
      values.containsKey(key.name);

  @override
  Future<void> write<T extends Object>(PreferenceKey<T> key, T value) async {
    writes.add(key.name);
    values[key.name] = value;
  }

  @override
  Future<void> remove<T extends Object>(PreferenceKey<T> key) async {
    values.remove(key.name);
  }
}
