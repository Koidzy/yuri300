import 'package:flutter/material.dart';
import 'package:flutter_quill/flutter_quill.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:yuri300/app/clipboard/forum_clipboard_runtime.dart';
import 'package:yuri300/app/localization/app_locale_resolution.dart';
import 'package:yuri300/app/settings/app_appearance_controller.dart';
import 'package:yuri300/app/settings/app_appearance_settings.dart';
import 'package:yuri300/app/startup/cache_cleanup_lifecycle_host.dart';
import 'package:yuri300/app/startup/message_attention_visibility_host.dart';
import 'package:yuri300/app/startup/message_attention_probe_host.dart';
import 'package:yuri300/app/theme/app_theme.dart';
import 'package:yuri300/features/forum/presentation/webview/waf_challenge_recovery_host.dart';
import 'package:yuri300/features/startup/presentation/daily_sign_in_automation_host.dart';
import 'package:yuri300/features/startup/presentation/main_shell_page.dart';
import 'package:yuri300/l10n/app_localizations.dart';

/// 应用根组件，仅负责主题与路由入口。
class Yuri300App extends ConsumerWidget {
  const Yuri300App({
    super.key,
    this.home = const DailySignInAutomationHost(
      child: CacheCleanupLifecycleHost(child: MainShellPage()),
    ),
  });

  final Widget home;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final clipboard = ref.watch(forumClipboardRuntimeProvider);
    final settings = ref
        .watch(appAppearanceControllerProvider)
        .maybeWhen(
          data: (settings) => settings,
          orElse: AppAppearanceSettings.defaults,
        );
    return MaterialApp(
      title: 'yuri300',
      debugShowCheckedModeBanner: false,
      theme: AppTheme.build(
        family: settings.themeFamily,
        brightness: Brightness.light,
      ),
      darkTheme: AppTheme.build(
        family: settings.themeFamily,
        brightness: Brightness.dark,
      ),
      themeMode: settings.themeMode,
      localizationsDelegates: const [
        ...AppLocalizations.localizationsDelegates,
        FlutterQuillLocalizations.delegate,
      ],
      locale: localeForAppLanguage(settings.languagePreference),
      localeListResolutionCallback: (locales, _) => resolveAppLocale(locales),
      supportedLocales: AppLocalizations.supportedLocales,
      navigatorObservers: [
        ref.watch(forumClipboardRouteObserverProvider),
        ref.watch(messageAttentionRouteObserverProvider),
      ],
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(
          // 全局字号：此前为 2.0；按用户要求收紧到现在的 60% → 1.2。
          textScaler: const TextScaler.linear(1.2),
        ),
        child: WafChallengeRecoveryHost(
          onBusyChanged: clipboard.setWafBusy,
          child: MessageAttentionProbeHost(
            child: child ?? const SizedBox.shrink(),
          ),
        ),
      ),
      home: home,
    );
  }
}
