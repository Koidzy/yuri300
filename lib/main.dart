import 'dart:async';

import 'package:flutter/material.dart';
import 'package:intl/date_symbol_data_local.dart' as date_symbol_data;
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';
import 'package:yuri300/app/yuri300_app.dart';
import 'package:yuri300/app/startup/app_bootstrap.dart';
import 'package:yuri300/app/startup/crash_reporting.dart';
import 'package:yuri300/app/startup/udp_log_broadcaster.dart';
import 'package:yuri300/core/media/global_image_cache_tuner.dart';
import 'package:yuri300/core/media/device_memory_profile.dart';
import 'package:yuri300/core/preferences/legacy_cache_root_preference_migrator.dart';
import 'package:yuri300/core/preferences/preferences_store.dart';

void main() {
  // 全局崩溃兜底总闸：包进 guarded zone 后，启动期与运行期的未捕获异常
  // （异步、平台通道、framework）都会被捕获并经 UDP 广播（不在本地写文件），
  // 而不是让进程裸崩且无痕迹。UdpLogBroadcaster.install 先初始化广播 socket，
  // CrashReporting.install 再补上 framework/平台两层的显式处理器。
  runZonedGuarded<Future<void>>(
    () async {
      WidgetsFlutterBinding.ensureInitialized();
      UdpLogBroadcaster.install();
      CrashReporting.install();
      final loadNavigationDock = LiquidGlassWidgets.initialize();
      await date_symbol_data.initializeDateFormatting();
      // 配置运行时解码图片缓存预算（区别于磁盘缓存上限），让可见区与上下缓冲区的
      // 已解码 bitmap 常驻内存，避免来回滚动时反复重新解码。
      final deviceMemoryProfile = await const DeviceMemoryProfileResolver()
          .resolve();
      DeviceMemoryProfileStore.current = deviceMemoryProfile;
      PlatformImageCacheTuner(deviceProfile: deviceMemoryProfile)
          .applyTo(PaintingBinding.instance.imageCache);
      final preferencesStore = SharedPreferencesStore();
      try {
        await LegacyCacheRootPreferenceMigrator(
          preferencesStore: preferencesStore,
        ).migrate();
      } catch (_) {
        // Cache-root retirement is retryable and must never block app startup.
      }
      final app = await bootstrapApplication(
        preferencesStore: preferencesStore,
        child: const Yuri300App(),
      );
      await loadNavigationDock;
      runApp(app);
    },
    (Object error, StackTrace stack) {
      CrashReporting.recordZoneError(error, stack);
    },
  );
}
