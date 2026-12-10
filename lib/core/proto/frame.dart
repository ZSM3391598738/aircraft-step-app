import 'dart:convert';

/// 设备上行报文：ESP32-C3 -> 手机 App
///
/// 协议约定：UTF-8 编码，一行一个 JSON，以 \n 结尾。
/// 例：{"v":0.082,"st":1,"n":128,"bat":86}
class DeviceFrame {
  /// 阶差值，单位 mm
  final double? value;

  /// 1 = 测量中，0 = 已停止
  final int? state;

  /// 采样序号，从 1 递增，用作曲线横轴
  final int? seq;

  /// 电量百分比 0-100
  final int? battery;

  /// 传感器原始距离，调试用
  final double? raw;

  /// 是否为心跳包
  final bool heartbeat;

  /// 握手包里的设备序列号
  final String? deviceSn;

  /// 握手包里的固件版本
  final String? firmware;

  const DeviceFrame({
    this.value,
    this.state,
    this.seq,
    this.battery,
    this.raw,
    this.heartbeat = false,
    this.deviceSn,
    this.firmware,
  });

  /// 是否带有效测量值
  bool get hasMeasurement => value != null;

  /// 解析一行文本，格式非法时返回 null（不抛异常，避免脏数据打断数据流）
  static DeviceFrame? tryParse(String line) {
    final text = line.trim();
    if (text.isEmpty) return null;
    try {
      final decoded = jsonDecode(text);
      if (decoded is! Map) return null;
      final m = Map<String, dynamic>.from(decoded);
      return DeviceFrame(
        value: (m['v'] as num?)?.toDouble(),
        state: (m['st'] as num?)?.toInt(),
        seq: (m['n'] as num?)?.toInt(),
        battery: (m['bat'] as num?)?.toInt(),
        raw: (m['raw'] as num?)?.toDouble(),
        heartbeat: m['hb'] == 1,
        deviceSn: m['dev'] as String?,
        firmware: m['fw'] as String?,
      );
    } catch (_) {
      return null;
    }
  }
}

/// 下行命令：手机 App -> ESP32-C3
class DeviceCommand {
  static String start() => jsonEncode({'cmd': 'start'});
  static String stop() => jsonEncode({'cmd': 'stop'});
  static String zero() => jsonEncode({'cmd': 'zero'});
  static String ping() => jsonEncode({'cmd': 'ping'});

  /// 设定报警阈值，单位 mm，例：{"cmd":"th","val":0.1}
  static String threshold(double mm) =>
      jsonEncode({'cmd': 'th', 'val': double.parse(mm.toStringAsFixed(3))});
}
