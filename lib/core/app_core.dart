import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../data/models.dart';
import '../data/session_repo.dart';
import 'net/mock_device.dart';
import 'net/tcp_client.dart';
import 'net/wifi_binder.dart';
import 'platform_cap.dart';
import 'proto/frame.dart';

/// 全局应用状态（单例）
///
/// 页面直接监听这里的 ValueNotifier 即可，无需引入状态管理框架。
class AppCore {
  AppCore._();
  static final AppCore i = AppCore._();

  final TcpClient tcp = TcpClient();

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
  final ValueNotifier<int> savedCount = ValueNotifier(0);
  final ValueNotifier<int> ngCount = ValueNotifier(0);

  /// 报警阈值 ±mm
  double threshold = 0.1;

  /// 设备热点信息
  String host = '192.168.4.1';
  String ssidPrefix = 'ESP32-C3-Detector';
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
    // 演示模式下由 mock 接管链路状态，忽略 TCP 层的状态变化
    tcp.stateStream.listen((s) {
      if (!mockMode) link.value = s;
    });
    tcp.frameStream.listen(_onFrame);
    mock.stream.listen(_onFrame);
  }

  /// 从本地读取上次保存的配置
  Future<void> loadSettings() async {
    final sp = await SharedPreferences.getInstance();
    threshold = sp.getDouble('threshold') ?? 0.1;
    host = sp.getString('host') ?? '192.168.4.1';
    port = sp.getInt('port') ?? 8080;
    ssidPrefix = sp.getString('ssid_prefix') ?? 'ESP32-C3-Detector';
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
    if (f.state != null) measuring.value = f.state == 1;
    if (!f.hasMeasurement) return;

    final v = f.value!;
    lastFrame.value = f;

    final buf = List<double>.from(series.value)..add(v);
    if (buf.length > 60) buf.removeRange(0, buf.length - 60);
    series.value = buf;

    final ng = v.abs() > threshold;
    if (ng) ngCount.value = ngCount.value + 1;

    _persist(v, f.seq ?? (++_localSeq), ng);
  }

  Future<void> _persist(double v, int seq, bool ng) async {
    final sid = sessionId;
    if (sid == null) return;
    savedCount.value = savedCount.value + 1;
    await SessionRepo.addRecord(
      MeasurementRecord(
        sessionId: sid,
        seq: seq,
        value: v,
        isNg: ng,
        ts: DateTime.now(),
      ),
    );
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

  /// 连接设备：先绑定 WiFi，再建 TCP
  Future<String?> connectDevice() async {
    if (mockMode) await stopMock();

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

  /// 进入演示模式：不连任何设备，本地生成数据
  ///
  /// 用于无硬件时验证全链路、现场演示和新人培训。
  /// 设备号固定 DEMO-C3-0000，报告会标注为演示数据。
  Future<void> startMock() async {
    await tcp.disconnect();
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
    await WifiBinder.unbind();
  }

  void send(String cmd) {
    if (mockMode) {
      mock.handle(cmd);
      return;
    }
    tcp.send(cmd);
  }
}
