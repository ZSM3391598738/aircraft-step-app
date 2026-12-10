import 'dart:async';
import 'dart:convert';
import 'dart:math';

import '../proto/frame.dart';

/// 演示模式数据源（无真实设备时使用）
///
/// 解决三个实际问题：
/// 1. 手上没有 ESP32-C3 硬件时，无法验证曲线、报警、记录、报告整条链路；
/// 2. 给客户/领导演示时必须接真机，现场没设备就讲不了；
/// 3. 新人培训不敢让他在真机上乱按。
///
/// 数据形态模拟滑动扫查：基础值在零点附近缓慢漂移 + 随机噪声，
/// 每隔一段随机出现一次阶差跳变并持续数帧，形成孤立的超差点——
/// 和真实扫过紧固件边缘时的曲线形状一致。
///
/// 设备序列号固定为 DEMO-C3-0000，报告会据此标注"演示数据"，
/// 避免模拟记录被误当成真实检测结果。
class MockDevice {
  MockDevice({this.interval = const Duration(milliseconds: 100)});

  /// 采样间隔，与真实设备协议一致（100ms 一帧）
  final Duration interval;

  /// 固定随机种子：每次演示曲线形态一致，便于对比和复现
  final Random _rand = Random(20261210);

  Timer? _timer;
  final StreamController<DeviceFrame> _ctrl =
      StreamController<DeviceFrame>.broadcast();

  int _seq = 0;
  double _base = 0;
  double _drift = 0;
  double _step = 0;
  int _stepLeft = 0;
  int _nextStepAt = 30;
  bool _running = false;

  Stream<DeviceFrame> get stream => _ctrl.stream;
  bool get running => _running;

  /// 启动数据流（先发握手包，再按间隔推帧）
  void start() {
    if (_timer != null) return;
    _seq = 0;
    _base = 0;
    _drift = 0;
    _step = 0;
    _stepLeft = 0;
    _nextStepAt = 30;
    _running = false;

    _ctrl.add(const DeviceFrame(
      deviceSn: 'DEMO-C3-0000',
      firmware: 'demo-1.0',
      battery: 86,
    ));

    _timer = Timer.periodic(interval, (_) => _tick());
  }

  void _tick() {
    if (!_running) {
      // 未开始测量时只发心跳，保持链路活性（与真实固件行为一致）
      _ctrl.add(const DeviceFrame(heartbeat: true, battery: 86));
      return;
    }

    _seq++;

    // 工件表面起伏：缓慢随机游走，限制在 ±0.05 内
    _base += (_rand.nextDouble() - 0.5) * 0.006;
    _base = _base.clamp(-0.05, 0.05).toDouble();

    // 高频抖动
    _drift += (_rand.nextDouble() - 0.5) * 0.002;
    _drift = _drift.clamp(-0.006, 0.006).toDouble();

    // 到点触发一次阶差跳变，持续 3-6 帧
    if (_stepLeft == 0 && _seq >= _nextStepAt) {
      final sign = _rand.nextBool() ? 1 : -1;
      _step = sign * (0.115 + _rand.nextDouble() * 0.07);
      _stepLeft = 3 + _rand.nextInt(4);
      _nextStepAt = _seq + 30 + _rand.nextInt(35);
    }

    double v = _base + _drift;
    if (_stepLeft > 0) {
      v += _step;
      _stepLeft--;
    }
    v += (_rand.nextDouble() - 0.5) * 0.003;

    final bat = 86 - (_seq ~/ 400);
    _ctrl.add(DeviceFrame(
      value: double.parse(v.toStringAsFixed(3)),
      state: 1,
      seq: _seq,
      battery: bat < 5 ? 5 : bat,
    ));
  }

  /// 处理 App 下发的命令，行为与固件保持一致
  void handle(String line) {
    String? cmd;
    try {
      final m = jsonDecode(line);
      if (m is Map) cmd = m['cmd'] as String?;
    } catch (_) {
      return;
    }
    if (cmd == null) return;

    if (cmd == 'start') {
      _running = true;
    } else if (cmd == 'stop') {
      _running = false;
    } else if (cmd == 'zero') {
      _base = 0;
      _drift = 0;
      _step = 0;
      _stepLeft = 0;
      _nextStepAt = _seq + 20;
    }
    // th / ping 无需处理：阈值判定在 App 侧完成
  }

  void stop() {
    _timer?.cancel();
    _timer = null;
    _running = false;
  }

  void dispose() {
    stop();
    _ctrl.close();
  }
}
