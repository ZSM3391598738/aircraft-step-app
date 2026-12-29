import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'package:win_ble/win_ble.dart' as wb;

import '../platform_cap.dart';
import '../proto/frame.dart';
import 'tcp_client.dart' show LinkState;
import 'win_ble_bootstrap.dart';

/// ESP32-C3 蓝牙（BLE）通道
///
/// 与 WiFi/TCP 共用同一套协议：UTF-8、一行一个 JSON、以 \n 结尾。
/// 只换传输层，AppCore 及上层业务完全不感知。
///
/// GATT 约定（Nordic UART Service，固件需照此实现）：
///   服务        6E400001-B5A3-F393-E0A9-E50E24DCCA9E
///   手机→设备   6E400002-...   写（Write 或 Write Without Response）
///   设备→手机   6E400003-...   通知（Notify）
///
/// 注意：ESP32-C3 只有 BLE 5.0，没有经典蓝牙（SPP），所以走 GATT。
///
/// 双端实现：
/// - 安卓：flutter_blue_plus（协商 MTU 247）；
/// - Windows：win_ble（WinRT 桥），写入按最小 MTU 保守分片（20 字节）。
/// 两端的收包解析（[_onPacket] / [_drainBuffer]）、看门狗、重连逻辑完全共用。
class BleClient {
  static const String serviceUuid = '6e400001-b5a3-f393-e0a9-e50e24dcca9e';
  static const String rxUuid = '6e400002-b5a3-f393-e0a9-e50e24dcca9e';
  static const String txUuid = '6e400003-b5a3-f393-e0a9-e50e24dcca9e';

  /// 蓝牙链路超时判定 5 秒（安卓通知偶有聚合延迟；WiFi 那条是 3 秒）
  static const Duration watchdogTimeout = Duration(seconds: 5);

  BluetoothDevice? _device;
  BluetoothCharacteristic? _rx;
  BluetoothCharacteristic? _tx;
  StreamSubscription<List<int>>? _txSub;
  StreamSubscription<BluetoothConnectionState>? _connSub;
  Timer? _watchdog;
  Timer? _retryTimer;

  // ── Windows 通道（win_ble）──
  String? _winAddress;
  bool _winWriteWithResponse = true;
  StreamSubscription? _winValSub;
  StreamSubscription<bool>? _winConnSub;

  /// 当前设备显示名（双端统一在这里存，界面直接读）
  String _name = '';

  /// 通知分片重组缓冲
  final List<int> _buf = <int>[];

  DateTime _lastRx = DateTime.fromMillisecondsSinceEpoch(0);
  bool _closing = false;
  bool _handlingLoss = false;
  int _attempt = 0;

  /// 最近一次失败原因（给界面直接展示）
  String lastError = '';

  /// 诊断统计：收到的原始字节、解析成功的帧数、最近一次指令下发结果
  ///
  /// 用来区分「App 指令没发出去」和「App 发出去了但设备没回数据」：
  /// 前者看 txStatus，后者看 rxFrames / rxBytes。
  final ValueNotifier<int> rxBytes = ValueNotifier<int>(0);
  final ValueNotifier<int> rxFrames = ValueNotifier<int>(0);
  final ValueNotifier<String> txStatus = ValueNotifier<String>('');

  /// 最近一包原始数据预览（可打印字符原样显示，控制字符转义）
  ///
  /// 收包解析不出帧时，界面直接显示它，方便判断固件到底发了什么：
  /// 是 JSON 但没换行、还是纯文本/二进制数据。
  final ValueNotifier<String> rxSample = ValueNotifier<String>('');
  DateTime _lastSampleAt = DateTime.fromMillisecondsSinceEpoch(0);

  final StreamController<LinkState> _stateCtrl =
      StreamController<LinkState>.broadcast();
  final StreamController<DeviceFrame> _frameCtrl =
      StreamController<DeviceFrame>.broadcast();

  Stream<LinkState> get stateStream => _stateCtrl.stream;
  Stream<DeviceFrame> get frameStream => _frameCtrl.stream;

  LinkState _state = LinkState.idle;
  LinkState get state => _state;

  /// 当前设备名（界面展示用）
  String get deviceName => _name;

  /// 连接指定设备。返回是否成功（失败会自动排队重连）。
  ///
  /// [device]：安卓为 flutter_blue_plus 的 BluetoothDevice，
  /// Windows 为蓝牙地址字符串（见 [BleScanItem.device]）。
  Future<bool> connectTo(Object device) async {
    _closing = false;
    _retryTimer?.cancel();
    await _teardown();
    if (PlatformCap.isWindows) {
      final addr = device as String;
      _device = null;
      _winAddress = addr;
      _name = addr;
    } else {
      final d = device as BluetoothDevice;
      _device = d;
      _winAddress = null;
      final p = d.platformName;
      final a = d.advName;
      _name = p.isNotEmpty ? p : (a.isNotEmpty ? a : d.remoteId.str);
    }
    rxBytes.value = 0;
    rxFrames.value = 0;
    txStatus.value = '';
    rxSample.value = '';
    _emit(LinkState.connecting);
    return _open();
  }

  Future<bool> _open() async {
    if (PlatformCap.isWindows) return _openWindows();
    final device = _device;
    if (device == null) return false;
    _handlingLoss = false;
    lastError = '';
    _buf.clear();
    try {
      // mtu: 247 —— 安卓连上后自动协商 MTU。
      // 默认 23（负载 20 字节）装不下一帧 ~38 字节的 JSON；
      // 协商到 247 后单包能带 244 字节，整帧一次走完。
      // 总是调用 connect：插件对"已连接"是幂等的，断线重连时缓存状态可能滞后，
      // 不再用 isConnected 做前置判断，避免缓存过期导致误跳过重连。
      await device.connect(timeout: const Duration(seconds: 12), mtu: 247);

      final services = await device.discoverServices();
      BluetoothCharacteristic? rx;
      BluetoothCharacteristic? tx;
      for (final s in services) {
        if (s.uuid.str128 != serviceUuid) continue;
        for (final c in s.characteristics) {
          if (c.uuid.str128 == rxUuid) rx = c;
          if (c.uuid.str128 == txUuid) tx = c;
        }
        if (rx != null || tx != null) break;
      }
      if (rx == null || tx == null) {
        lastError =
            '设备没有暴露约定的蓝牙服务（UART 6E400001…）。请确认固件已实现约定的 GATT 服务与两个特征。';
        await _teardown();
        _emit(LinkState.failed);
        _scheduleRetry();
        return false;
      }

      _rx = rx;
      _tx = tx;

      await tx.setNotifyValue(true);
      _txSub = tx.onValueReceived.listen(
        _onPacket,
        onError: (_) {},
        cancelOnError: false,
      );

      _connSub = device.connectionState.listen((s) {
        if (s == BluetoothConnectionState.disconnected && !_closing) {
          _handleLost();
        }
      });

      _lastRx = DateTime.now();
      _attempt = 0;
      _startWatchdog();
      _emit(LinkState.connected);
      return true;
    } catch (e) {
      lastError = '蓝牙连接失败：$e';
      await _teardown();
      _emit(LinkState.failed);
      _scheduleRetry();
      return false;
    }
  }

  /// Windows 通道连接（win_ble / WinRT）
  ///
  /// 与安卓流程一一对应：连接 → 找服务 → 找两个特征 → 订阅通知 → 开看门狗。
  Future<bool> _openWindows() async {
    final addr = _winAddress;
    if (addr == null) return false;
    _handlingLoss = false;
    lastError = '';
    _buf.clear();
    try {
      await ensureWinBleReady();
      await wb.WinBle.connect(addr).timeout(const Duration(seconds: 14));

      final services = await wb.WinBle.discoverServices(
        addr,
        forceRefresh: true,
      ).timeout(const Duration(seconds: 10));
      final hasService = services.any((s) => s.toLowerCase() == serviceUuid);
      if (!hasService) {
        lastError =
            '设备没有暴露约定的蓝牙服务（UART 6E400001…）。请确认固件已实现约定的 GATT 服务与两个特征。';
        await _teardown();
        _emit(LinkState.failed);
        _scheduleRetry();
        return false;
      }

      final chars = await wb.WinBle.discoverCharacteristics(
        address: addr,
        serviceId: serviceUuid,
        forceRefresh: true,
      ).timeout(const Duration(seconds: 10));
      wb.BleCharacteristic? rx;
      wb.BleCharacteristic? tx;
      for (final c in chars) {
        final u = c.uuid.toLowerCase();
        if (u == rxUuid) rx = c;
        if (u == txUuid) tx = c;
      }
      if (rx == null || tx == null) {
        lastError =
            '设备没有暴露约定的蓝牙特征（6E400002 写 / 6E400003 通知）。请核对固件 GATT 定义。';
        await _teardown();
        _emit(LinkState.failed);
        _scheduleRetry();
        return false;
      }
      // 优先用带响应写（固件侧 Write 回调）；只有无响应写时才退回无响应
      _winWriteWithResponse =
          rx.properties.write == true || rx.properties.writeWithoutResponse != true;

      await wb.WinBle.subscribeToCharacteristic(
        address: addr,
        serviceId: serviceUuid,
        characteristicId: txUuid,
      ).timeout(const Duration(seconds: 10));

      await _winValSub?.cancel();
      _winValSub = wb.WinBle.characteristicValueStreamOf(
        address: addr,
        serviceId: serviceUuid,
        characteristicId: txUuid,
      ).listen(
        (v) {
          if (v is! List) return;
          final bytes = <int>[];
          for (final e in v) {
            if (e is int) bytes.add(e);
          }
          if (bytes.isNotEmpty) _onPacket(bytes);
        },
        onError: (_) {},
        cancelOnError: false,
      );

      await _winConnSub?.cancel();
      _winConnSub = wb.WinBle.connectionStreamOf(addr).listen((connected) {
        if (!connected && !_closing) _handleLost();
      });

      _lastRx = DateTime.now();
      _attempt = 0;
      _startWatchdog();
      _emit(LinkState.connected);
      return true;
    } catch (e) {
      lastError = '蓝牙连接失败：$e';
      await _teardown();
      _emit(LinkState.failed);
      _scheduleRetry();
      return false;
    }
  }

  /// 收到一包通知字节：按换行或 JSON 花括号边界拆帧
  void _onPacket(List<int> data) {
    _lastRx = DateTime.now();
    if (data.isEmpty) return;
    rxBytes.value = rxBytes.value + data.length;
    _noteSample(_preview(data, 160));
    _buf.addAll(data);
    // 防御：异常数据不无限堆积
    if (_buf.length > 8192) {
      _buf.clear();
      return;
    }
    _drainBuffer();
  }

  /// 消耗缓冲区，产出所有完整报文
  ///
  /// 不再依赖「一行一个 JSON」的换行切分（现场固件可能漏发换行、
  /// 一行里连写多个 JSON，或把 JSON 美化分成多行输出），
  /// 改为直接找 '{'、按花括号配对切出每个 JSON 对象，换行只当普通空白。
  /// 兼容情况：
  /// 1. 标准 `{...}\n`；
  /// 2. 连写 `{...}{...}` 或漏换行；
  /// 3. 行首/帧间有杂字符；
  /// 4. 某帧少尾括号：遇到换行先把该行当候选试解析，不卡死。
  void _drainBuffer() {
    while (_buf.isNotEmpty) {
      // 找到第一个 '{'，丢掉前面的杂字符
      var start = -1;
      for (var i = 0; i < _buf.length; i++) {
        if (_buf[i] == 0x7B) {
          start = i;
          break;
        }
      }
      if (start < 0) {
        // 一个 '{' 都没有：全是杂数据。多的话记样本并清空，少的话留着等后续字节
        if (_buf.length > 64) {
          _noteSample(_preview(_buf, 160));
          _buf.clear();
        }
        return;
      }
      if (start > 0) _buf.removeRange(0, start);

      final end = _findJsonEnd();
      if (end >= 0) {
        final line = _buf.sublist(0, end + 1);
        _buf.removeRange(0, end + 1);
        if (!_emitLine(line)) _noteSample(_preview(line, 160));
        continue;
      }

      // 花括号还没配对完：若中间已有换行，先把这一整行当候选试一次。
      // 能解析（含正则兜底）就先产出，避免固件 JSON 少一个 '}' 时永远卡住。
      final nl = _buf.indexOf(0x0A);
      if (nl > 0) {
        final cand = _buf.sublist(0, nl);
        final text = utf8.decode(cand, allowMalformed: true).trim();
        if (text.isNotEmpty && DeviceFrame.tryParse(text) != null) {
          _buf.removeRange(0, nl + 1);
          _emitLine(cand);
          continue;
        }
      }

      // 防御：异常数据（如固件反复发半截）不无限堆积，丢一个字节重新对齐
      if (_buf.length > 4096) {
        _buf.removeRange(0, 1);
        continue;
      }
      return;
    }
  }

  /// 找到当前缓冲区第一个 JSON 对象的结束位置（配对花括号，忽略字符串里的括号）
  int _findJsonEnd() {
    var depth = 0;
    var inStr = false;
    var esc = false;
    for (var i = 0; i < _buf.length; i++) {
      final b = _buf[i];
      if (inStr) {
        if (esc) {
          esc = false;
        } else if (b == 0x5C) {
          esc = true;
        } else if (b == 0x22) {
          inStr = false;
        }
        continue;
      }
      if (b == 0x22) {
        inStr = true;
      } else if (b == 0x7B) {
        depth++;
      } else if (b == 0x7D) {
        depth--;
        if (depth == 0) return i;
      }
    }
    return -1;
  }

  bool _emitLine(List<int> lineBytes) {
    if (lineBytes.isEmpty) return false;
    final line = utf8.decode(lineBytes, allowMalformed: true).trim();
    if (line.isEmpty) return false;
    final frame = DeviceFrame.tryParse(line);
    if (frame != null) {
      if (!_frameCtrl.isClosed) {
        rxFrames.value = rxFrames.value + 1;
        _frameCtrl.add(frame);
      }
      return true;
    }
    if (line.length >= 1) {
      _noteSample(line.length > 160 ? line.substring(0, 160) : line);
    }
    return false;
  }

  /// 原始数据样本最多每 500ms 更新一次，避免高速通知时频繁刷新界面
  void _noteSample(String text) {
    final now = DateTime.now();
    if (now.difference(_lastSampleAt).inMilliseconds < 500) return;
    _lastSampleAt = now;
    rxSample.value = text;
  }

  /// 把原始字节转成可读预览：可打印字符原样，换行/回车转义，其余用点代替
  String _preview(List<int> bytes, int maxLen) {
    final sb = StringBuffer();
    final n = bytes.length < maxLen ? bytes.length : maxLen;
    for (var i = 0; i < n; i++) {
      final b = bytes[i];
      if (b == 0x0A) {
        sb.write('\\n');
      } else if (b == 0x0D) {
        sb.write('\\r');
      } else if (b >= 0x20 && b <= 0x7E) {
        sb.writeCharCode(b);
      } else {
        sb.write('.');
      }
    }
    if (bytes.length > maxLen) sb.write('…');
    return sb.toString();
  }

  /// 发送一条命令（自动补 \n，按 MTU 分片）
  ///
  /// 返回是否成功写出。失败原因写入 [txStatus]，界面会据此提示，
  /// 不再默默吞掉，避免用户点按钮后毫无反应。
  Future<bool> send(String line) async {
    if (PlatformCap.isWindows) return _sendWindows(line);
    final rx = _rx;
    final device = _device;
    if (rx == null || device == null) {
      txStatus.value = '指令未发送：蓝牙通道未就绪（设备可能已断开）';
      return false;
    }
    try {
      final bytes = utf8.encode('$line\n');
      var mtu = 23;
      try {
        mtu = device.mtuNow;
      } catch (_) {
        mtu = 23;
      }
      if (mtu < 23) mtu = 23;
      final step = mtu - 3; // 单次写/通知的负载上限 = MTU - 3
      final noResp = rx.properties.writeWithoutResponse;
      for (var i = 0; i < bytes.length; i += step) {
        final end = (i + step < bytes.length) ? i + step : bytes.length;
        await rx.write(bytes.sublist(i, end), withoutResponse: noResp);
        if (end < bytes.length) {
          // 分片之间留一点间隔，避免撑爆 C3 的接收队列
          await Future<void>.delayed(const Duration(milliseconds: 12));
        }
      }
      txStatus.value = '已发送：$line';
      return true;
    } catch (e) {
      txStatus.value = '发送失败：$e';
      return false;
    }
  }

  /// Windows 通道发送指令（win_ble）
  ///
  /// 按最小 MTU（23 → 负载 20 字节）保守分片，任何固件端写法都能接住；
  /// 指令最长也就 20 字节左右，通常一包发完。
  Future<bool> _sendWindows(String line) async {
    final addr = _winAddress;
    if (addr == null || _state != LinkState.connected) {
      txStatus.value = '指令未发送：蓝牙通道未就绪（设备可能已断开）';
      return false;
    }
    try {
      final bytes = utf8.encode('$line\n');
      const step = 20;
      for (var i = 0; i < bytes.length; i += step) {
        final end = (i + step < bytes.length) ? i + step : bytes.length;
        await wb.WinBle.write(
          address: addr,
          service: serviceUuid,
          characteristic: rxUuid,
          data: Uint8List.fromList(bytes.sublist(i, end)),
          writeWithResponse: _winWriteWithResponse,
        ).timeout(const Duration(seconds: 5));
        if (end < bytes.length) {
          await Future<void>.delayed(const Duration(milliseconds: 12));
        }
      }
      txStatus.value = '已发送：$line';
      return true;
    } catch (e) {
      txStatus.value = '发送失败：$e';
      return false;
    }
  }

  void _startWatchdog() {
    _watchdog?.cancel();
    _watchdog = Timer.periodic(const Duration(seconds: 1), (_) {
      if (DateTime.now().difference(_lastRx) > watchdogTimeout) {
        _handleLost();
      }
    });
  }

  /// 断线统一处理：只处理一次，随后排队重连
  void _handleLost() {
    if (_handlingLoss || _closing) return;
    _handlingLoss = true;
    _watchdog?.cancel();
    _watchdog = null;
    _txSub?.cancel();
    _txSub = null;
    _connSub?.cancel();
    _connSub = null;
    _winValSub?.cancel();
    _winValSub = null;
    _winConnSub?.cancel();
    _winConnSub = null;
    _rx = null;
    _tx = null;
    _buf.clear();
    _emit(LinkState.lost);
    _scheduleRetry();
  }

  void _scheduleRetry() {
    // Windows 通道没有 _device，用 _winAddress 判断是否有可重连的目标
    if (_closing || (_device == null && _winAddress == null)) return;
    _retryTimer?.cancel();
    _attempt = (_attempt + 1).clamp(1, 3);
    _retryTimer = Timer(Duration(seconds: _attempt), () {
      if (!_closing) _open();
    });
  }

  void _emit(LinkState s) {
    _state = s;
    if (!_stateCtrl.isClosed) _stateCtrl.add(s);
  }

  Future<void> _teardown() async {
    _watchdog?.cancel();
    _watchdog = null;
    await _txSub?.cancel();
    _txSub = null;
    await _connSub?.cancel();
    _connSub = null;
    await _winValSub?.cancel();
    _winValSub = null;
    await _winConnSub?.cancel();
    _winConnSub = null;
    _rx = null;
    _tx = null;
    _buf.clear();
  }

  /// 主动断开（用户退出连接或切换到 WiFi 时调用，不再自动重连）
  Future<void> disconnect() async {
    _closing = true;
    _retryTimer?.cancel();
    _retryTimer = null;
    await _teardown();
    final d = _device;
    _device = null;
    final addr = _winAddress;
    _winAddress = null;
    if (d != null) {
      try {
        await d.disconnect(timeout: 4);
      } catch (_) {
        // 未连接或系统已断开时会抛，忽略
      }
    }
    if (addr != null) {
      try {
        await wb.WinBle.disconnect(addr).timeout(const Duration(seconds: 3));
      } catch (_) {
        // 未连接或桥程序已退出时会抛，忽略
      }
    }
    _emit(LinkState.idle);
  }

  Future<void> dispose() async {
    _closing = true;
    _retryTimer?.cancel();
    await _teardown();
    await _stateCtrl.close();
    await _frameCtrl.close();
  }
}
