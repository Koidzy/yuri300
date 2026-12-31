import 'package:yuri300/app/settings/app_appearance_settings.dart';

abstract class AppAppearanceSettingsRepository {
  Future<AppAppearanceSettings> load();

  Future<void> save(AppAppearanceSettings settings);
}

class SharedPrefsAppAppearanceSettingsRepository
    implements AppAppearanceSettingsRepository {
  @override
  Future<AppAppearanceSettings> load() async {
    // 外观已写死：月白 + 跟随系统 + 简体中文。忽略历史保存的偏好。
    return AppAppearanceSettings.defaults();
  }

  @override
  Future<void> save(AppAppearanceSettings settings) async {
    // 外观已写死，不再持久化任何偏好。
  }
}
