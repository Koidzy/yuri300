import 'dart:async';
import 'dart:convert';
import 'dart:io';

/// UDP 广播日志：把日志实时发到局域网，**不在本地写任何文件**。
///
/// 调试端（同一网段的电脑）在 [port] 端口监听即可实时收到，用于定位崩溃与
/// 并发问题（例如多个小说同时同步章节、更新流加载时的闪退）。整条链路尽力而为：
/// 广播器自身绝不抛出异常；socket 尚未就绪时日志直接丢弃，不阻塞、不重试。
class UdpLogBroadcaster {
  UdpLogBroadcaster._();

  /// 广播目标端口；调试端用 UDP 工具监听此端口收日志。
  static const int port = 42100;

  /// 单条日志最大字符数。超长截断，避免 UDP 包过大被网络丢弃或分片丢失。
  static const int _maxMessageLength = 1500;

  static RawDatagramSocket? _socket;
  static bool _installAttempted = false;

  /// 缓存的广播目标。install 时预计算；[broadcast] 直接用它同步完成——崩溃
  /// 场景进程随时终止，不能指望异步枚举网卡来得及跑完。
  static List<InternetAddress>? _cachedTargets;

  /// 初始化 UDP socket。启动时调用一次；重复调用会被忽略。
  static void install() {
    if (_installAttempted) {
      return;
    }
    _installAttempted = true;
    // 绑定是异步的；就绪前的日志直接丢弃，对尽力而为的诊断通道可接受。
    unawaited(_openSocket());
    // 预计算广播目标，让后续广播能同步完成（见 _cachedTargets）。
    unawaited(_refreshTargets());
  }

  static Future<void> _openSocket() async {
    try {
      final socket = await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0);
      socket.broadcastEnabled = true;
      _socket = socket;
    } catch (_) {
      // 绑定失败（权限/网络栈未就绪）则保持 null，后续广播静默跳过。
      _socket = null;
    }
  }

  static Future<void> _refreshTargets() async {
    try {
      _cachedTargets = (await _broadcastTargets()).toList();
    } catch (_) {
      // 枚举失败也保底受限广播地址，别让整条链路静默失声。
      _cachedTargets = <InternetAddress>[InternetAddress('255.255.255.255')];
    }
  }

  /// 广播一条日志。[category] 为类别（crash / sync / load …），[message] 为内容。
  /// 尽力而为，绝不抛出，且**同步完成**——崩溃时进程随时终止，发送不能丢进
  /// 异步任务等枚举网卡，必须当场发出。socket/目标未就绪时静默丢弃。
  static void broadcast(String category, String message) {
    final socket = _socket;
    final targets = _cachedTargets;
    if (socket == null || targets == null || targets.isEmpty) {
      return;
    }
    try {
      final timestamp = DateTime.now().toIso8601String();
      var body = message;
      if (body.length > _maxMessageLength) {
        body = '${body.substring(0, _maxMessageLength)}…(truncated)';
      }
      final bytes = utf8.encode('[$timestamp][$category] $body');
      for (final target in targets) {
        try {
          socket.send(bytes, target, port);
        } catch (_) {
          // 单个目标不可达不影响其余目标。
        }
      }
    } catch (_) {
      // 诊断绝不能把 App 拖崩。
    }
  }

  /// 受限广播地址 + 每个 IPv4 接口的子网广播地址（按 /24 推断，覆盖常见家庭/
  /// 办公 Wi-Fi）。监听端在同一网段即可收到。
  static Future<Iterable<InternetAddress>> _broadcastTargets() async {
    final targets = <InternetAddress>[InternetAddress('255.255.255.255')];
    try {
      for (final interface in await NetworkInterface.list()) {
        for (final address in interface.addresses) {
          if (address.type != InternetAddressType.IPv4 || address.isLoopback) {
            continue;
          }
          final parts = address.address.split('.');
          if (parts.length == 4) {
            targets.add(
              InternetAddress('${parts[0]}.${parts[1]}.${parts[2]}.255'),
            );
          }
        }
      }
    } catch (_) {
      // 拿不到接口列表时只用受限广播地址兜底。
    }
    return targets;
  }
}