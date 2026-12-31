import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:yuri300/core/preferences/preference_keys.dart';
import 'package:yuri300/core/preferences/preferences_providers.dart';

enum AppUiStyle {
  classic,
  glassPremium,
  glassStandard;

  // 外观已写死为液态玻璃 Standard。
  static const defaultStyle = glassStandard;
}

final appUiStyleControllerProvider =
    AsyncNotifierProvider<AppUiStyleController, AppUiStyle>(
      AppUiStyleController.new,
    );

final class AppUiStyleController extends AsyncNotifier<AppUiStyle> {
  Future<void> _pendingWrite = Future<void>.value();

  @override
  Future<AppUiStyle> build() async {
    // 外观已写死为液态玻璃 Standard，忽略历史保存的风格。
    return AppUiStyle.glassStandard;
  }

  Future<void> setStyle(AppUiStyle style) {
    final write = _pendingWrite.then((_) async {
      if (!ref.mounted) return;
      final current = state.value ?? await future;
      if (!ref.mounted || current == style) return;

      await ref
          .read(preferencesStoreProvider)
          .write(PreferenceKeys.appUiStyle, style.name);
      if (ref.mounted) state = AsyncData(style);
    });
    // A failed write must not prevent the next selection from being saved.
    _pendingWrite = write.then<void>(
      (_) {},
      onError: (Object _, StackTrace _) {},
    );
    return write;
  }
}
