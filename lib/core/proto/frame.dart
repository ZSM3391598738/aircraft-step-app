import 'dart:convert';

/// 设备上行报文：ESP32-C3 -> 手机 App
///
/// 协议约定（WiFi/TCP 与蓝牙 BLE 通用）：UTF-8 编码的 JSON。
/// 标准写法：一行一个 JSON，以 \n 结尾，例：
///   {"v":0.082,"st":1,"n":128,"bat":86}
///
/// 现场固件当前实际下发的字段是另一套命名：
///   {"d1":32.136,"d2":null,"delta":-0.336,"dir":"DOWN",...}
/// 所以这里做字段别名兼容：
///   value  <- v 或 delta（阶差值）
///   raw    <- raw 或 d1（传感器原始位移）
/// 另外固件发的 JSON 可能有小语法问题（多余逗号、缺尾括号），
/// 解析时逐级容错，保证「只要字段在，数据就能显示出来」。
class DeviceFrame {
  /// 阶差值，单位 mm
  final double? value;

  /// 1 = 测量中，0 = 已停止（固件可不发）
  final int? state;

  /// 采样序号，从 1 递增，用作曲线横轴（固件可不发）
  final int? seq;

  /// 电量百分比 0-100（固件可不发）
  final int? battery;

  /// 传感器原始距离，调试用
  final double? raw;

  /// 固件第一路传感器读数（mm）
  final double? d1;

  /// 固件第二路传感器读数（mm），未接或未读到时为 null
  final double? d2;

  /// 阶差变化方向："UP" / "DOWN" 等
  final String? direction;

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
    this.d1,
    this.d2,
    this.direction,
    this.heartbeat = false,
    this.deviceSn,
    this.firmware,
  });

  /// 是否带有效测量值
  bool get hasMeasurement => value != null;

  /// 是否带现场固件的那几个扩展字段（用于界面回显，方便比对传感器面板）
  bool get hasExtraSensorInfo =>
      d1 != null ||
      d2 != null ||
      (direction != null && direction!.isNotEmpty);

  /// 解析一段文本里的一个 JSON 对象，格式非法时返回 null（不抛异常）
  ///
  /// 容错顺序：
  /// 1. 标准 JSON 解析；
  /// 2. 去掉尾随逗号 / NaN / Infinity 后再解析；
  /// 3. 仍失败时用正则从原文抠出已知字段（固件手工拼 JSON 少了括号也能出数据）。
  static DeviceFrame? tryParse(String line) {
    var text = line.trim();
    if (text.isEmpty) return null;
    // 去掉 JSON 对象前后的杂字符（残留换行、前缀、半截尾巴）
    final start = text.indexOf('{');
    final end = text.lastIndexOf('}');
    if (start >= 0 && end > start) {
      text = text.substring(start, end + 1);
    }

    Map<String, dynamic>? map = _decodeObject(text);
    if (map == null) {
      final fixed = text
          .replaceAll(RegExp(r',\s*([}\]])'), r'$1')
          .replaceAll(RegExp(r'\bNaN\b'), 'null')
          .replaceAll(RegExp(r'-?\bInfinity\b'), 'null');
      map = _decodeObject(fixed);
    }
    if (map == null) map = _extractFields(text);
    if (map == null) return null;
    return _fromMap(map);
  }

  static Map<String, dynamic>? _decodeObject(String text) {
    try {
      final decoded = jsonDecode(text);
      if (decoded is! Map) return null;
      return Map<String, dynamic>.from(decoded);
    } catch (_) {
      return null;
    }
  }

  /// 正则兜底：从坏掉的 JSON 文本里抠出 "key":value 对
  static Map<String, dynamic>? _extractFields(String text) {
    final re = RegExp(
      r'"([A-Za-z_][A-Za-z0-9_]*)"\s*:\s*("([^"]*)"|[^,}\s]+)',
    );
    final map = <String, dynamic>{};
    for (final m in re.allMatches(text)) {
      final key = m.group(1);
      if (key == null) continue;
      final quoted = m.group(3);
      if (quoted != null) {
        map[key] = quoted;
        continue;
      }
      final token = (m.group(2) ?? '').trim();
      if (token.isEmpty || token == 'null') continue;
      if (token == 'true') {
        map[key] = true;
        continue;
      }
      if (token == 'false') {
        map[key] = false;
        continue;
      }
      map[key] = num.tryParse(token) ?? token;
    }
    return map.isEmpty ? null : map;
  }

  static DeviceFrame _fromMap(Map<String, dynamic> m) {
    return DeviceFrame(
      value: _asDouble(m['v']) ??
          _asDouble(m['delta']) ??
          _asDouble(m['value']) ??
          _asDouble(m['gap']),
      state: _asInt(m['st']) ?? _asInt(m['state']),
      seq: _asInt(m['n']) ?? _asInt(m['seq']),
      battery: _asInt(m['bat']) ?? _asInt(m['battery']),
      raw: _asDouble(m['raw']) ?? _asDouble(m['d1']),
      d1: _asDouble(m['d1']),
      d2: _asDouble(m['d2']),
      direction: _asString(m['dir']) ?? _asString(m['direction']),
      heartbeat: m['hb'] == 1 || m['hb'] == true,
      deviceSn: _asString(m['dev']) ?? _asString(m['sn']),
      firmware: _asString(m['fw']) ?? _asString(m['ver']),
    );
  }

  static double? _asDouble(dynamic v) {
    if (v is num) return v.toDouble();
    if (v is String) return double.tryParse(v.trim());
    return null;
  }

  static int? _asInt(dynamic v) {
    if (v is int) return v;
    if (v is num) return v.round();
    if (v is String) return int.tryParse(v.trim()) ?? double.tryParse(v.trim())?.round();
    return null;
  }

  static String? _asString(dynamic v) {
    if (v == null) return null;
    if (v is String) return v.isEmpty ? null : v;
    return v.toString();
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
