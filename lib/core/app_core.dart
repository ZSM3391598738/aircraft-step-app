import 'package:flutter/foundation.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../data/models.dart';
import '../data/session_repo.dart';
import 'net/ble_client.dart';
import 'net/mock_device.dart';
import 'net/tcp_client.dart';
import 'net/wifi_binder.dart';
import 'platform_cap.dart';
import 'proto/frame.dart';

/// 手机与设备的两种连接方式
enum TransportMode {
  /// 2.4G WiFi 热点 + TCP
  wifi,

  /// 蓝牙 BLE（GATT UART）
  ble,
}

/// 全局应用状态（单例）
///
/// 页面直接监听这里的 ValueNotifier 即可，无需引入状态管理框架。
class AppCore {
  AppCore._();
  static final AppCore i = AppCore._();

  final TcpClient tcp = TcpClient();

  /// 蓝牙通道（ESP32-C3 BLE，GATT UART）
  final BleClient ble = BleClient();

  /// 当前使用的连接方式（发送命令时路由到对应通道）
  TransportMode transport = TransportMode.wifi;

  /// 演示模式数据源（无真实设备时使用）
  final MockDevice mock = MockDevice();

  /// 当前是否处于演示模式
  bool mockMode = false;

  final ValueNotifier<LinkState> link = ValueNotifier(LinkState.idle);
  final ValueNotifier<DeviceFrame?> lastFrame = ValueNotifier(null);
  final ValueNotifier<List<double>> series = ValueNotifier(const <double>[]);
  final ValueNotifier<int> battery = ValueNotifier(-1);
  final ValueNotifier<String> deviceSn = ValueNotifier('');
  final ValueNotifier<String> firmware = ValueNotifier('');
  final ValueNotifier<bool> measuring = ValueNotifier(false);

  /// 固件是否有回传 st（测量状态）字段
  ///
  /// 现场固件只发 d1/d2/delta/dir，不带 st，此时「开始/停止测量」按钮
  /// 不能干等设备确认，改由 App 自己切换状态（见 MeasurePage._toggleMeasure）。
  /// 一旦收到带 st 的帧，就以设备为准。
  bool deviceReportsState = false;
  final ValueNotifier<int> savedCount = ValueNotifier(0);
  final ValueNotifier<int> ngCount = ValueNotifier(0);

  /// 报警阈值 ±mm
  double threshold = 0.1;

  /// 设备热点信息
  String host = '192.168.4.1';
  String ssidPrefix = 'ESP32C3 Dev Module';
  int port = 8080;

  /// 当前会话
  int? sessionId;
  String workOrder = '';
  String operatorName = '';

  int _localSeq = 0;
  bool _inited = false;

  void init() {
    if (_inited) return;
    _inited = true;
    // 演示模式下由 mock 接管链路状态，忽略两个真实通道的状态变化；
    // 两个通道同时最多只有一个在用，按 transport 过滤，避免互相覆盖状态
    tcp.stateStream.listen((s) {
      if (!mockMode && transport == TransportMode.wifi) link.value = s;
    });
    ble.stateStream.listen((s) {
      if (!mockMode && transport == TransportMode.ble) link.value = s;
    });
    tcp.frameStream.listen(_onFrame);
    ble.frameStream.listen(_onFrame);
    mock.stream.listen(_onFrame);
  }

  /// 从本地读取上次保存的配置
  Future<void> loadSettings() async {
    final sp = await SharedPreferences.getInstance();
    threshold = sp.getDouble('threshold') ?? 0.1;
    host = sp.getString('host') ?? '192.168.4.1';
    port = sp.getInt('port') ?? 8080;
    final savedPrefix = sp.getString('ssid_prefix');
    // 旧版本默认值迁移：老用户之前保存过旧默认名，自动升级为新默认名
    ssidPrefix = (savedPrefix == null || savedPrefix == 'ESP32-C3-Detector')
        ? 'ESP32C3 Dev Module'
        : savedPrefix;
    tcp.host = host;
    tcp.port = port;
  }

  Future<void> saveSettings({
    required double newThreshold,
    required String newHost,
    required int newPort,
    required String newSsidPrefix,
  }) async {
    threshold = newThreshold;
    host = newHost;
    port = newPort;
    ssidPrefix = newSsidPrefix;
    tcp.host = newHost;
    tcp.port = newPort;
    final sp = await SharedPreferences.getInstance();
    await sp.setDouble('threshold', newThreshold);
    await sp.setString('host', newHost);
    await sp.setInt('port', newPort);
    await sp.setString('ssid_prefix', newSsidPrefix);
  }

  /// 接收一帧设备数据
  void _onFrame(DeviceFrame f) {
    if (f.deviceSn != null && f.deviceSn!.isNotEmpty) {
      deviceSn.value = f.deviceSn!;
    }
    if (f.firmware != null && f.firmware!.isNotEmpty) {
      firmware.value = f.firmware!;
    }
    if (f.battery != null) battery.value = f.battery!;
    if (f.state != null) {
      deviceReportsState = true;
      measuring.value = f.state == 1;
    }
    // 先记录最近一帧（包含 d1/d2/dir 等扩展字段，供测量页诊断回显），
    // 再判断是否有可绘制的测量值
    lastFrame.value = f;
    if (!f.hasMeasurement) return;

    final v = f.value!;

    final buf = List<double>.from(series.value)..add(v);
    if (buf.length > 60) buf.removeRange(0, buf.length - 60);
    series.value = buf;

    // 注意：这里不再逐帧写库。
    // 现场作业只认可「操作者按下确认那一刻的读数」和「归零基准」，
    // 连续帧只用于实时显示/曲线/超差报警，落库由 recordCurrent / recordZero 完成。
  }

  /// 当前可记录的读数（最近一帧的阶差值），无数据时为 null
  double? get currentValue => lastFrame.value?.value;

  /// 把当前显示的数值存成一条「确认记录」
  ///
  /// 按一次存一条，可连续多次按；每次都是独立记录（序号递增）。
  /// 返回是否写入成功（无数据或会话未开始返回 false）。
  Future<bool> recordCurrent() async {
    final v = currentValue;
    if (v == null) return false;
    final ng = v.abs() > threshold;
    final ok = await _persist(v, ++_localSeq, ng, MeasurementRecord.kindMeasure);
    if (ok && ng) ngCount.value = ngCount.value + 1;
    return ok;
  }

  /// 把「置零」那一刻的读数存成一条归零记录（基准值，不参与判定统计）
  ///
  /// 返回是否写入成功（无数据或会话未开始返回 false）。
  Future<bool> recordZero() async {
    final v = currentValue;
    if (v == null) return false;
    return _persist(v, ++_localSeq, false, MeasurementRecord.kindZero);
  }

  Future<bool> _persist(double v, int seq, bool ng, String kind) async {
    final sid = sessionId;
    if (sid == null) return false;
    await SessionRepo.addRecord(
      MeasurementRecord(
        sessionId: sid,
        seq: seq,
        value: v,
        isNg: ng,
        ts: DateTime.now(),
        kind: kind,
      ),
    );
    savedCount.value = savedCount.value + 1;
    return true;
  }

  /// 开始一次新会话（进入测量页前调用）
  Future<void> startSession({
    required String workOrder,
    required String operator,
  }) async {
    this.workOrder = workOrder;
    operatorName = operator;
    _localSeq = 0;
    savedCount.value = 0;
    ngCount.value = 0;
    series.value = const <double>[];
    lastFrame.value = null;
    sessionId = await SessionRepo.createSession(
      MeasurementSession(
        workOrder: workOrder,
        operator: operator,
        deviceSn: deviceSn.value,
        firmware: firmware.value,
        threshold: threshold,
        startedAt: DateTime.now(),
      ),
    );
  }

  /// 结束会话
  Future<void> endSession() async {
    final sid = sessionId;
    if (sid != null) {
      await SessionRepo.finishSession(sid, DateTime.now());
    }
  }

  /// 判定一个值的结论文案
  String judge(double v) => v.abs() > threshold ? '超差' : '合格';

  /// 连接设备（WiFi 热点 + TCP）：先绑定 WiFi，再建 TCP
  Future<String?> connectDevice() async {
    if (mockMode) await stopMock();
    // 切到 WiFi 前先把蓝牙通道断干净，避免两条链路同时回数据
    await ble.disconnect();
    transport = TransportMode.wifi;
    _resetHandshake();

    // 电脑端不做热点名校验：
    // Windows 连上无互联网的热点不会切回其他网络，无需绑定进程网络；
    // 且 netsh 在部分环境读不到 SSID，强行校验会误拦正常连接。
    if (PlatformCap.isDesktop) {
      final ok = await tcp.connect();
      if (!ok) {
        return '打不开设备端口 $host:$port。请确认电脑已连上热点 $ssidPrefix，且设备已上电';
      }
      return null;
    }

    final info = await WifiBinder.current();
    if (!info.isWifi) {
      return '手机当前没有连接 WiFi，请先连上设备热点 ${ssidPrefix}';
    }
    if (!info.looksLikeDevice(ssidPrefix)) {
      return '当前连接的是「${info.ssid}」，不是设备热点。请先连 ${ssidPrefix}（注意必须是 2.4G）';
    }
    await WifiBinder.bind();
    final ok = await tcp.connect();
    if (!ok) {
      return 'WiFi 已连接，但打不开设备端口 $host:$port。请确认设备已上电、端口与固件一致';
    }
    return null;
  }

  /// 连接设备（蓝牙 BLE）
  ///
  /// 蓝牙不需要连热点、也不占 WiFi，所以先断开 TCP 并解绑 WiFi 路由，
  /// 避免两套通道并存打架。
  Future<String?> connectBle(BluetoothDevice device) async {
    if (mockMode) await stopMock();
    if (PlatformCap.isDesktop) {
      return '电脑端蓝牙将在下一阶段支持，当前请使用 WiFi 连接';
    }
    await tcp.disconnect();
    if (!PlatformCap.isDesktop) await WifiBinder.unbind();
    transport = TransportMode.ble;
    _resetHandshake();

    final ok = await ble.connectTo(device);
    if (!ok) {
      final e = ble.lastError;
      return e.isNotEmpty
          ? e
          : '蓝牙连接失败。请确认设备已上电、在手机 1 米内，然后重试';
    }
    return null;
  }

  /// 新建连接前清掉上一次设备握手信息，避免把旧设备号带进新会话
  void _resetHandshake() {
    deviceSn.value = '';
    firmware.value = '';
    battery.value = -1;
    deviceReportsState = false;
  }

  /// 进入演示模式：不连任何设备，本地生成数据
  ///
  /// 用于无硬件时验证全链路、现场演示和新人培训。
  /// 设备号固定 DEMO-C3-0000，报告会标注为演示数据。
  Future<void> startMock() async {
    await tcp.disconnect();
    await ble.disconnect();
    transport = TransportMode.wifi;
    mockMode = true;
    deviceSn.value = 'DEMO-C3-0000';
    firmware.value = 'demo-1.0';
    battery.value = 86;
    mock.start();
    link.value = LinkState.connected;
  }

  Future<void> stopMock() async {
    mock.stop();
    mockMode = false;
    link.value = LinkState.idle;
  }

  Future<void> disconnectDevice() async {
    if (mockMode) {
      await stopMock();
      return;
    }
    await tcp.disconnect();
    await ble.disconnect();
    await WifiBinder.unbind();
  }

  /// 下发一条命令，返回是否成功交给通道
  ///
  /// 蓝牙通道是异步写特征值，失败原因在 [BleClient.txStatus] 里；
  /// 界面据此弹出提示，而不是点了按钮完全没反应。
  Future<bool> send(String cmd) async {
    if (mockMode) {
      mock.handle(cmd);
      return true;
    }
    if (transport == TransportMode.ble) {
      return ble.send(cmd);
    }
    tcp.send(cmd);
    return true;
  }
}
