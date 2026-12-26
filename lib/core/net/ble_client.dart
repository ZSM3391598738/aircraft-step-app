import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';

import '../proto/frame.dart';
import 'tcp_client.dart' show LinkState;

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

  final StreamController<LinkState> _stateCtrl =
      StreamController<LinkState>.broadcast();
  final StreamController<DeviceFrame> _frameCtrl =
      StreamController<DeviceFrame>.broadcast();

  Stream<LinkState> get stateStream => _stateCtrl.stream;
  Stream<DeviceFrame> get frameStream => _frameCtrl.stream;

  LinkState _state = LinkState.idle;
  LinkState get state => _state;

  /// 当前设备名（界面展示用）
  String get deviceName {
    final d = _device;
    if (d == null) return '';
    final p = d.platformName;
    if (p.isNotEmpty) return p;
    final a = d.advName;
    if (a.isNotEmpty) return a;
    return d.remoteId.str;
  }

  /// 连接指定设备。返回是否成功（失败会自动排队重连）。
  Future<bool> connectTo(BluetoothDevice device) async {
    _closing = false;
    _retryTimer?.cancel();
    await _teardown();
    _device = device;
    rxBytes.value = 0;
    rxFrames.value = 0;
    txStatus.value = '';
    _emit(LinkState.connecting);
    return _open();
  }

  Future<bool> _open() async {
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

  /// 收到一包通知字节：按 \n 切行，不完整的留在缓冲里等下一包
  void _onPacket(List<int> data) {
    _lastRx = DateTime.now();
    if (data.isEmpty) return;
    rxBytes.value = rxBytes.value + data.length;
    _buf.addAll(data);
    // 防御：异常数据不无限堆积
    if (_buf.length > 8192) {
      _buf.clear();
      return;
    }
    while (true) {
      final idx = _buf.indexOf(0x0A); // '\n'
      if (idx < 0) break;
      final lineBytes = _buf.sublist(0, idx);
      _buf.removeRange(0, idx + 1);
      if (lineBytes.isEmpty) continue;
      final line = utf8.decode(lineBytes, allowMalformed: true).trim();
      if (line.isEmpty) continue;
      final frame = DeviceFrame.tryParse(line);
      if (frame != null && !_frameCtrl.isClosed) {
        rxFrames.value = rxFrames.value + 1;
        _frameCtrl.add(frame);
      }
    }
  }

  /// 发送一条命令（自动补 \n，按 MTU 分片）
  ///
  /// 返回是否成功写出。失败原因写入 [txStatus]，界面会据此提示，
  /// 不再默默吞掉，避免用户点按钮后毫无反应。
  Future<bool> send(String line) async {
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
    _rx = null;
    _tx = null;
    _buf.clear();
    _emit(LinkState.lost);
    _scheduleRetry();
  }

  void _scheduleRetry() {
    if (_closing || _device == null) return;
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
    if (d != null) {
      try {
        await d.disconnect(timeout: 4);
      } catch (_) {
        // 未连接或系统已断开时会抛，忽略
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
