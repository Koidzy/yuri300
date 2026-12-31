import 'package:flutter/material.dart';
import 'package:yuri300/app/theme/app_component_theme_builder.dart';
import 'package:yuri300/app/theme/app_theme_family.dart';
import 'package:yuri300/app/theme/app_theme_palette.dart';
import 'package:yuri300/app/theme/app_theme_semantics.dart';
import 'package:yuri300/app/theme/forum_thread_badge_theme.dart';

/// Yuri300 全局主题入口。
final class AppTheme {
  const AppTheme._();

  /// 全局默认字体（方正楷体简体），随 pubspec.yaml 的 fonts 声明捆绑。
  static const String defaultFontFamily = 'FZKaitiSC';

  static ThemeData light() {
    return build(
      family: AppThemeFamily.warmPaper,
      brightness: Brightness.light,
    );
  }

  static ThemeData dark() {
    return build(family: AppThemeFamily.warmPaper, brightness: Brightness.dark);
  }

  static ThemeData build({
    required AppThemeFamily family,
    required Brightness brightness,
  }) {
    return _buildTheme(AppThemePalette.resolve(family, brightness));
  }

  static ThemeData _buildTheme(AppThemePalette palette) {
    // 全局字体加粗（用户要求）：从 Material 默认 textTheme 出发——它的样式不带
    // 显式颜色，颜色仍由 colorScheme 解析——把每档字重统一提到 bold。
    // TextTheme.apply 没有 fontWeight 参数，这里逐个 Material 3 角色重设字重。
    final baseTextTheme = ThemeData(
      useMaterial3: true,
      brightness: palette.brightness,
    ).textTheme;
    TextStyle? bolden(TextStyle? style) =>
        style?.copyWith(fontWeight: FontWeight.bold);
    final boldTextTheme = baseTextTheme.copyWith(
      displayLarge: bolden(baseTextTheme.displayLarge),
      displayMedium: bolden(baseTextTheme.displayMedium),
      displaySmall: bolden(baseTextTheme.displaySmall),
      headlineLarge: bolden(baseTextTheme.headlineLarge),
      headlineMedium: bolden(baseTextTheme.headlineMedium),
      headlineSmall: bolden(baseTextTheme.headlineSmall),
      titleLarge: bolden(baseTextTheme.titleLarge),
      titleMedium: bolden(baseTextTheme.titleMedium),
      titleSmall: bolden(baseTextTheme.titleSmall),
      bodyLarge: bolden(baseTextTheme.bodyLarge),
      bodyMedium: bolden(baseTextTheme.bodyMedium),
      bodySmall: bolden(baseTextTheme.bodySmall),
      labelLarge: bolden(baseTextTheme.labelLarge),
      labelMedium: bolden(baseTextTheme.labelMedium),
      labelSmall: bolden(baseTextTheme.labelSmall),
    );
    final colorScheme = _buildColorScheme(palette).copyWith(
      primary: palette.primary,
      onPrimary: palette.onPrimary,
      surface: palette.surface,
      onSurface: palette.onSurface,
      surfaceContainerLowest: palette.surfaceContainerLowest,
      surfaceContainer: palette.surfaceContainer,
      surfaceContainerHighest: palette.surfaceContainerHighest,
      onSurfaceVariant: palette.onSurfaceVariant,
      outlineVariant: palette.outlineVariant,
      secondaryContainer: palette.secondaryContainer,
      onSecondaryContainer: palette.onSecondaryContainer,
    );
    return ThemeData(
      fontFamily: defaultFontFamily,
      useMaterial3: true,
      brightness: palette.brightness,
      colorScheme: colorScheme,
      textTheme: boldTextTheme,
      scaffoldBackgroundColor: palette.scaffoldBackground,
      appBarTheme: AppComponentThemeBuilder.appBarTheme(palette),
      navigationBarTheme: AppComponentThemeBuilder.navigationBarTheme(palette),
      popupMenuTheme: AppComponentThemeBuilder.popupMenuTheme(colorScheme),
      menuTheme: AppComponentThemeBuilder.menuTheme(colorScheme),
      dropdownMenuTheme: AppComponentThemeBuilder.dropdownMenuTheme(
        colorScheme,
      ),
      bottomSheetTheme: AppComponentThemeBuilder.bottomSheetTheme(colorScheme),
      dialogTheme: AppComponentThemeBuilder.dialogTheme(colorScheme),
      snackBarTheme: AppComponentThemeBuilder.snackBarTheme(colorScheme),
      segmentedButtonTheme: AppComponentThemeBuilder.segmentedButtonTheme(
        colorScheme,
      ),
      sliderTheme: AppComponentThemeBuilder.sliderTheme(colorScheme),
      listTileTheme: AppComponentThemeBuilder.listTileTheme(colorScheme),
      dividerTheme: AppComponentThemeBuilder.dividerTheme(colorScheme),
      iconButtonTheme: AppComponentThemeBuilder.iconButtonTheme(colorScheme),
      inputDecorationTheme: AppComponentThemeBuilder.inputDecorationTheme(
        colorScheme,
      ),
      chipTheme: AppComponentThemeBuilder.chipTheme(colorScheme),
      cardTheme: AppComponentThemeBuilder.cardTheme(colorScheme),
      extensions: <ThemeExtension<dynamic>>[
        ForumThreadBadgeTheme.fromColorScheme(
          colorScheme,
          standardBackground: palette.appBarBackground,
          standardForeground: palette.appBarForeground,
        ),
        palette.brightness == Brightness.dark
            ? Yuri300ThemeExtension.dark(palette)
            : Yuri300ThemeExtension.light(palette),
      ],
    );
  }

  static ColorScheme _buildColorScheme(AppThemePalette palette) {
    return ColorScheme.fromSeed(
      seedColor: palette.seedColor,
      brightness: palette.brightness,
    );
  }
}
