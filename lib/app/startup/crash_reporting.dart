import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'package:yuri300/app/startup/udp_log_broadcaster.dart';

/// 全局崩溃兜底 + 运行轨迹面包屑。
///
/// 日志目录（手机文件管理器可见）：
///
///   /storage/emulated/0/Android/data/com.adws.y300x/files/crash/
///     ├── last_crash.log   Dart framework / platform / zone 未捕获异常
///     ├── session.log      最近运行轨迹面包屑（同步阶段、进度、内存 RSS）
///     ├── anr.log          Kotlin 侧主线程卡死看门狗（>5s 无响应）
///     └── mem.log          Kotlin 侧每 10s 的 Java 堆 / PSS 采样
///
/// 三层兜底：
/// 1. `runZonedGuarded`（在 main.dart 安装）捕获 root zone 的未捕获异步错误；
/// 2. [FlutterError.onError] 捕获 framework 错误（build/layout/paint）；
/// 3. [PlatformDispatcher.onError] 捕获平台通道错误。
class CrashReporting {
  CrashReporting._();

  static bool _installed = false;
  static Future<void> _writeChain = Future<void>.value();
  static String _sessionId = '';
  static int _crumbSeq = 0;

  static void Function(FlutterErrorDetails details)? _previousFrameworkOnError;

  static void install() {
    if (_installed) {
      return;
    }
    _installed = true;
    _sessionId = DateTime.now().toIso8601String();
    _writeSessionHeader();

    _previousFrameworkOnError = FlutterError.onError;
    FlutterError.onError = (FlutterErrorDetails details) {
      _record('framework', details.exception, details.stack, details);
      _previousFrameworkOnError?.call(details);
    };

    PlatformDispatcher.instance.onError = (Object error, StackTrace stack) {
      _record('platform', error, stack, null);
      return true;
    };
  }

  static void recordZoneError(Object error, StackTrace stack) {
    _record('zone', error, stack, null);
  }

  /// 记录一条轻量运行轨迹（不抛异常、串行写盘），用于进程被原生层直接
  /// 杀死后还原「死前正在做什么」。
  static void breadcrumb(String tag, String message) {
    if (!_installed) return;
    final seq = ++_crumbSeq;
    final ts = DateTime.now().toIso8601String();
    final rss = _rssMb();
    final line = '#$seq [$ts][$tag] $message (rss=${rss}MB)\n';
    UdpLogBroadcaster.broadcast('crumb-$tag', message);
    _appendFile('session.log', line, capBytes: 48 * 1024);
  }

  static String _rssMb() {
    try {
      return (ProcessInfo.currentRss / (1024 * 1024)).toStringAsFixed(0);
    } catch (_) {
      return '?';
    }
  }

  static String _systemSummary() {
    String rss = '?', maxRss = '?', cpus = '?';
    try {
      rss = (ProcessInfo.currentRss / (1024 * 1024)).toStringAsFixed(0);
      maxRss = (ProcessInfo.maxRss / (1024 * 1024)).toStringAsFixed(0);
      cpus = '${Platform.numberOfProcessors}';
    } catch (_) {}
    return 'os=${Platform.operatingSystem} ${Platform.operatingSystemVersion} '
        'cpus=$cpus rss=${rss}MB maxRss=${maxRss}MB';
  }

  static void _record(
    String kind,
    Object? error,
    StackTrace? stack,
    Object? detail,
  ) {
    UdpLogBroadcaster.broadcast(
      'crash-$kind',
      'error: $error\n--- stack ---\n${stack?.toString() ?? '(unavailable)'}',
    );
    final timestamp = DateTime.now().toIso8601String();
    final buffer = StringBuffer()
      ..writeln('=== [$timestamp][$kind] ===')
      ..writeln('session: $_sessionId crumb=$_crumbSeq')
      ..writeln('sys: ${_systemSummary()}')
      ..writeln('error: $error');
    if (detail is FlutterErrorDetails) {
      buffer.writeln(
        'context: ${detail.context} library=${detail.library} '
        'silent=${detail.silent}',
      );
      if (detail.informationCollector != null) {
        try {
          for (final line in detail.informationCollector!()) {
            buffer.writeln(
              'info: ${line.toStringDeep().trim().replaceAll('\n', ' | ')}',
            );
          }
        } catch (_) {}
      }
    }
    buffer
      ..writeln('--- stack ---')
      ..writeln(stack?.toString() ?? '(unavailable)')
      ..writeln();
    _appendFile(
      'last_crash.log',
      buffer.toString(),
      capBytes: 96 * 1024,
      keepBytes: 48 * 1024,
    );
  }

  static void _writeSessionHeader() {
    _appendFile(
      'session.log',
      '\n===== APP START [$_sessionId] pid=$pid '
      '${_systemSummary()} =====\n',
      capBytes: 48 * 1024,
    );
  }

  static void _appendFile(
    String name,
    String text, {
    required int capBytes,
    int? keepBytes,
  }) {
    _writeChain = _writeChain.then((_) async {
      try {
        final file = await _resolveLogFile(name);
        await file.writeAsString(text, mode: FileMode.append, flush: true);
        final length = await file.length();
        if (length > capBytes) {
          final bytes = await file.readAsBytes();
          final keep = keepBytes ?? (capBytes ~/ 2);
          final start = bytes.length > keep ? bytes.length - keep : 0;
          await file.writeAsBytes(
            bytes.sublist(start),
            mode: FileMode.write,
            flush: true,
          );
        }
      } catch (_) {
        // 日志落盘失败不影响主流程。
      }
    });
  }

  /// 优先外部专属目录（文件管理器可见），失败则退回私有支持目录。
  static Future<File> _resolveLogFile(String name) async {
    Directory? base;
    try {
      base = await getExternalStorageDirectory();
    } catch (_) {
      base = null;
    }
    if (base == null) {
      base = await getApplicationSupportDirectory();
    }
    final crashDir = Directory('${base.path}/crash');
    if (!await crashDir.exists()) {
      await crashDir.create(recursive: true);
    }
    return File('${crashDir.path}/$name');
  }
}