import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/app_core.dart';
import '../../core/net/tcp_client.dart';
import '../../core/platform_cap.dart';
import '../../core/proto/frame.dart';
import '../../core/theme.dart';

/// P2 实时测量页
class MeasurePage extends StatefulWidget {
  const MeasurePage({super.key});

  @override
  State<MeasurePage> createState() => _MeasurePageState();
}

class _MeasurePageState extends State<MeasurePage> {
  DateTime _lastBuzz = DateTime.fromMillisecondsSinceEpoch(0);
  bool _wasNg = false;

  @override
  void initState() {
    super.initState();
    AppCore.i.lastFrame.addListener(_onValueChanged);
  }

  @override
  void dispose() {
    AppCore.i.lastFrame.removeListener(_onValueChanged);
    super.dispose();
  }

  /// 震动反馈
  ///
  /// Windows 没有 HapticFeedback 平台通道，直接调用会抛
  /// MissingPluginException（不崩溃，但每次超差都刷一条异常日志）。
  /// 电脑端的等效反馈是界面变红，见 _ValueCard。
  void _buzz() {
    if (PlatformCap.isDesktop) return;
    HapticFeedback.heavyImpact();
  }

  /// 超差时震动提醒（现场戴手套、强光下看屏幕不便，震动是最直接的反馈）
  void _onValueChanged() {
    final f = AppCore.i.lastFrame.value;
    if (f?.value == null) return;
    final ng = f!.value!.abs() > AppCore.i.threshold;
    if (ng && !_wasNg) {
      final now = DateTime.now();
      if (now.difference(_lastBuzz).inMilliseconds > 350) {
        _lastBuzz = now;
        _buzz();
      }
    }
    _wasNg = ng;
  }

  Future<void> _toggleMeasure() async {
    final wasMeasuring = AppCore.i.measuring.value;
    final ok = await AppCore.i.send(
      wasMeasuring ? DeviceCommand.stop() : DeviceCommand.start(),
    );
    if (!PlatformCap.isDesktop) HapticFeedback.selectionClick();
    if (!mounted) return;
    if (!ok) {
      final detail = AppCore.i.ble.txStatus.value;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(detail.isNotEmpty ? detail : '指令发送失败，请检查连接'),
        ),
      );
      return;
    }
    // 设备回传 st 时按钮以设备为准；现场固件不回 st，
    // 就由 App 自己切换，否则按钮会一直停在「开始测量」。
    if (!AppCore.i.deviceReportsState) {
      AppCore.i.measuring.value = !wasMeasuring;
    }
    // 按钮是否变为「停止测量」以设备回传的 st 字段为准；
    // 这里先给一句即时反馈，避免用户以为按钮没反应。
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          wasMeasuring
              ? '已发送「停止测量」指令，等待设备确认…'
              : '已发送「开始测量」指令，等待设备回传数据…',
        ),
        duration: const Duration(seconds: 2),
      ),
    );
  }

  Future<void> _zero() async {
    // 先把置零这一刻的读数记为「归零数据」，再下发置零指令
    final recorded = await AppCore.i.recordZero();
    final ok = await AppCore.i.send(DeviceCommand.zero());
    AppCore.i.series.value = const <double>[];
    if (!PlatformCap.isDesktop) HapticFeedback.selectionClick();
    if (!mounted) return;
    final detail = AppCore.i.ble.txStatus.value;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          !ok
              ? (detail.isNotEmpty ? detail : '置零指令发送失败')
              : (recorded ? '已下发置零指令，并记录归零数据' : '已下发置零指令'),
        ),
      ),
    );
  }

  /// 确认记录：把当前显示的读数存成一条记录
  ///
  /// 可多次按，每按一次存一条；没有数据时不记录并提示。
  Future<void> _confirm() async {
    final v = AppCore.i.currentValue;
    if (v == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('当前没有可记录的数值，请等待设备回传数据'),
          duration: Duration(seconds: 2),
        ),
      );
      return;
    }
    final ok = await AppCore.i.recordCurrent();
    if (!PlatformCap.isDesktop) HapticFeedback.mediumImpact();
    if (!mounted) return;
    if (!ok) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('记录失败：会话未开始，请返回重新进入检测'),
          duration: Duration(seconds: 2),
        ),
      );
      return;
    }
    final ng = v.abs() > AppCore.i.threshold;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          '已记录第 ${AppCore.i.savedCount.value} 条：'
          '${v >= 0 ? '+' : ''}${v.toStringAsFixed(3)} mm'
          '（${ng ? '超差' : '合格'}）',
        ),
        duration: const Duration(seconds: 2),
      ),
    );
  }

  Future<void> _editThreshold() async {
    final ctrl = TextEditingController(
      text: AppCore.i.threshold.toStringAsFixed(3),
    );
    final v = await showDialog<double>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppColors.card,
        title: const Text('报警阈值'),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          decoration: const InputDecoration(
            labelText: '允许偏差 ±mm',
            suffixText: 'mm',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () {
              final parsed = double.tryParse(ctrl.text.trim());
              Navigator.pop(ctx, parsed);
            },
            child: const Text('确定'),
          ),
        ],
      ),
    );
    if (v == null || v <= 0) return;
    await AppCore.i.saveSettings(
      newThreshold: v,
      newHost: AppCore.i.host,
      newPort: AppCore.i.port,
      newSsidPrefix: AppCore.i.ssidPrefix,
    );
    await AppCore.i.send(DeviceCommand.threshold(v));
    if (!mounted) return;
    setState(() {});
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('阈值已设为 ±${v.toStringAsFixed(3)} mm')),
    );
  }

  Future<void> _finish() async {
    await AppCore.i.send(DeviceCommand.stop());
    await AppCore.i.endSession();
    if (!mounted) return;
    Navigator.of(context).pushReplacementNamed('/records');
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        leading: IconButton(
          icon: const Icon(Icons.close),
          tooltip: '结束本次检测',
          onPressed: _finish,
        ),
        title: const Text('实时测量'),
        actions: [
          IconButton(
            icon: const Icon(Icons.list_alt),
            tooltip: '记录',
            onPressed: () => Navigator.of(context).pushNamed('/records'),
          ),
        ],
      ),
      body: Column(
        children: [
          if (AppCore.i.mockMode) const _DemoBanner(),
          _StatusBar(),
          if (!AppCore.i.mockMode &&
              AppCore.i.transport == TransportMode.ble)
            const _BleDiagBar(),
          Expanded(
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
              child: Column(
                children: [
                  _ValueCard(threshold: AppCore.i.threshold),
                  const SizedBox(height: 12),
                  _TrendCard(threshold: AppCore.i.threshold),
                  const SizedBox(height: 12),
                  _ControlPanel(
                    onToggle: _toggleMeasure,
                    onConfirm: _confirm,
                    onZero: _zero,
                    onThreshold: _editThreshold,
                    onFinish: _finish,
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// 演示模式提示条
///
/// 必须显眼：模拟数据不能被误当成真实检测结果。
class _DemoBanner extends StatelessWidget {
  const _DemoBanner();

  @override
  Widget build(BuildContext context) {
    const amber = Color(0xFFF59E0B);
    return Container(
      margin: const EdgeInsets.fromLTRB(16, 8, 16, 0),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
      decoration: BoxDecoration(
        color: amber.withOpacity(0.14),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: amber.withOpacity(0.45)),
      ),
      child: Row(
        children: [
          const Icon(Icons.science_outlined, size: 16, color: amber),
          const SizedBox(width: 8),
          const Expanded(
            child: Text(
              '演示模式 · 数据为模拟生成，不可用于验收',
              style: TextStyle(fontSize: 12, color: amber),
            ),
          ),
        ],
      ),
    );
  }
}

/// 蓝牙诊断条：显示「收了多少字节/帧、指令发没发出去」
///
/// 用来一眼区分三类问题：
/// - 收包 0 字节：蓝牙 GATT 连上了，但设备没有发通知（固件侧 notify 没做/没数据）
/// - 收包有字节但帧数 0：设备发了数据，但格式不对（缺 \n、不是 JSON 行）
/// - 指令发送失败：手机写特征值被拒绝（权限/特征属性问题）
class _BleDiagBar extends StatelessWidget {
  const _BleDiagBar();

  static String _mm(double? v) => v == null ? '--' : v.toStringAsFixed(3);

  @override
  Widget build(BuildContext context) {
    final ble = AppCore.i.ble;
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
      child: AnimatedBuilder(
        animation: Listenable.merge([
          ble.rxBytes,
          ble.rxFrames,
          ble.txStatus,
          ble.rxSample,
          AppCore.i.lastFrame,
        ]),
        builder: (_, __) {
          final frames = ble.rxFrames.value;
          final bytes = ble.rxBytes.value;
          final tx = ble.txStatus.value;
          final sample = ble.rxSample.value;
          final f = AppCore.i.lastFrame.value;
          final rxText = frames == 0
              ? (bytes == 0
                  ? '蓝牙已连接，尚未收到设备数据（检查固件通知 6E400003 是否在发）'
                  : '已收 $bytes 字节但还没解析出完整 JSON（看下方原始数据）')
              : '已收设备 $frames 帧 / $bytes 字节';
          final text = tx.isEmpty ? rxText : '$rxText · $tx';
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                text,
                style: const TextStyle(
                  fontSize: 11,
                  color: AppColors.textSub,
                  height: 1.4,
                ),
              ),
              if (frames == 0 && bytes > 0 && sample.isNotEmpty) ...[
                const SizedBox(height: 2),
                Text(
                  '原始数据：$sample',
                  maxLines: 4,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 11,
                    color: AppColors.textSub,
                    height: 1.35,
                    fontFamily: 'monospace',
                  ),
                ),
              ],
              if (frames > 0 && f != null && f.hasExtraSensorInfo) ...[
                const SizedBox(height: 2),
                Text(
                  '设备读数：d1=${_mm(f.d1)}  d2=${_mm(f.d2)}'
                  '${f.direction != null ? '  方向 ${f.direction}' : ''}',
                  style: const TextStyle(
                    fontSize: 11,
                    color: AppColors.textSub,
                    height: 1.35,
                    fontFamily: 'monospace',
                  ),
                ),
              ],
            ],
          );
        },
      ),
    );
  }
}

/// 顶部状态条：连接状态 / 电量 / 设备号
class _StatusBar extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<LinkState>(
      valueListenable: AppCore.i.link,
      builder: (context, state, _) {
        final (label, color) = AppCore.i.mockMode
            ? ('演示模式', const Color(0xFFF59E0B))
            : switch (state) {
                LinkState.connected => ('已连接', AppColors.ok),
                LinkState.connecting => ('连接中', const Color(0xFFF59E0B)),
                LinkState.lost => ('已断开，重连中', AppColors.ng),
                LinkState.failed => ('连接失败', AppColors.ng),
                LinkState.idle => ('未连接', AppColors.textSub),
              };
        return Container(
          margin: const EdgeInsets.fromLTRB(16, 0, 16, 8),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          decoration: BoxDecoration(
            color: AppColors.card,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: AppColors.line),
          ),
          child: Row(
            children: [
              Container(
                width: 8,
                height: 8,
                decoration: BoxDecoration(color: color, shape: BoxShape.circle),
              ),
              const SizedBox(width: 8),
              Text(
                label,
                style: TextStyle(fontSize: 13, color: color),
              ),
              if (!AppCore.i.mockMode && state == LinkState.connected) ...[
                const SizedBox(width: 6),
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                  decoration: BoxDecoration(
                    color: AppColors.line,
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Text(
                    AppCore.i.transport == TransportMode.ble ? '蓝牙' : 'WiFi',
                    style: const TextStyle(
                      fontSize: 11,
                      color: AppColors.textSub,
                    ),
                  ),
                ),
              ],
              const SizedBox(width: 16),
              const Icon(Icons.battery_full, size: 15, color: AppColors.textSub),
              const SizedBox(width: 4),
              ValueListenableBuilder<int>(
                valueListenable: AppCore.i.battery,
                builder: (_, b, __) => Text(
                  b < 0 ? '--' : '$b%',
                  style: const TextStyle(
                    fontSize: 13,
                    color: AppColors.textSub,
                  ),
                ),
              ),
              const Spacer(),
              ValueListenableBuilder<String>(
                valueListenable: AppCore.i.deviceSn,
                builder: (_, sn, __) => Text(
                  sn.isEmpty ? '未握手' : sn,
                  style: const TextStyle(
                    fontSize: 12,
                    color: AppColors.textSub,
                    fontFamily: 'monospace',
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

/// 主数值显示
class _ValueCard extends StatelessWidget {
  final double threshold;
  const _ValueCard({required this.threshold});

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<DeviceFrame?>(
      valueListenable: AppCore.i.lastFrame,
      builder: (context, frame, _) {
        final v = frame?.value;
        final has = v != null;
        final ng = has && v.abs() > threshold;
        final color = !has
            ? AppColors.textSub
            : (ng ? AppColors.ng : AppColors.ok);
        final text = has
            ? '${v >= 0 ? '+' : ''}${v.toStringAsFixed(3)}'
            : '--.---';

        return AnimatedContainer(
          duration: const Duration(milliseconds: 150),
          width: double.infinity,
          padding: const EdgeInsets.symmetric(vertical: 26, horizontal: 20),
          decoration: BoxDecoration(
            color: ng ? AppColors.ng.withOpacity(0.12) : AppColors.card,
            borderRadius: BorderRadius.circular(18),
            border: Border.all(
              color: ng ? AppColors.ng : AppColors.line,
              width: ng ? 1.5 : 1,
            ),
          ),
          child: Column(
            children: [
              Text(
                has ? (ng ? '超差' : '合格') : '等待数据',
                style: TextStyle(
                  fontSize: 14,
                  color: has ? color : AppColors.textSub,
                  letterSpacing: 2,
                ),
              ),
              const SizedBox(height: 6),
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.baseline,
                textBaseline: TextBaseline.alphabetic,
                children: [
                  Text(
                    text,
                    style: TextStyle(
                      fontSize: 62,
                      fontWeight: FontWeight.w700,
                      color: color,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    'mm',
                    style: TextStyle(fontSize: 18, color: color),
                  ),
                ],
              ),
              const SizedBox(height: 4),
              Text(
                '阈值 ±${threshold.toStringAsFixed(3)} mm',
                style: const TextStyle(
                  fontSize: 12,
                  color: AppColors.textSub,
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

/// 趋势曲线
class _TrendCard extends StatelessWidget {
  final double threshold;
  const _TrendCard({required this.threshold});

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 200,
      padding: const EdgeInsets.fromLTRB(12, 12, 12, 8),
      decoration: BoxDecoration(
        color: AppColors.card,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: AppColors.line),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            '最近 60 点趋势',
            style: TextStyle(fontSize: 13, color: AppColors.textSub),
          ),
          const SizedBox(height: 8),
          Expanded(
            child: ValueListenableBuilder<List<double>>(
              valueListenable: AppCore.i.series,
              builder: (context, data, _) => CustomPaint(
                painter: _TrendPainter(data: data, threshold: threshold),
                size: Size.infinite,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _TrendPainter extends CustomPainter {
  final List<double> data;
  final double threshold;

  _TrendPainter({required this.data, required this.threshold});

  @override
  void paint(Canvas canvas, Size size) {
    final grid = Paint()
      ..color = AppColors.line
      ..strokeWidth = 0.6;
    final dash = Paint()
      ..color = AppColors.ng.withOpacity(0.75)
      ..strokeWidth = 1;
    final zeroLine = Paint()
      ..color = AppColors.textSub.withOpacity(0.45)
      ..strokeWidth = 1;

    // 纵轴范围：保证阈值线始终在可视区内
    double maxAbs = threshold * 1.6;
    for (final d in data) {
      maxAbs = math.max(maxAbs, d.abs() * 1.15);
    }
    if (maxAbs < 0.05) maxAbs = 0.05;

    final midY = size.height / 2;
    final scaleY = (size.height / 2) / maxAbs;

    // 横向网格
    for (var i = 0; i <= 4; i++) {
      final y = size.height * i / 4;
      canvas.drawLine(Offset(0, y), Offset(size.width, y), grid);
    }

    // 零线
    canvas.drawLine(Offset(0, midY), Offset(size.width, midY), zeroLine);

    // 上下阈值虚线
    _drawDashedH(canvas, midY - threshold * scaleY, size.width, dash);
    _drawDashedH(canvas, midY + threshold * scaleY, size.width, dash);

    if (data.length < 2) return;

    // 折线
    final stepX = size.width / 59;
    final path = Path();
    for (var i = 0; i < data.length; i++) {
      final x = i * stepX;
      final y = midY - data[i] * scaleY;
      if (i == 0) {
        path.moveTo(x, y);
      } else {
        path.lineTo(x, y);
      }
    }
    canvas.drawPath(
      path,
      Paint()
        ..color = AppColors.accent
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2
        ..strokeJoin = StrokeJoin.round,
    );

    // 最新点高亮
    final lastX = (data.length - 1) * stepX;
    final lastY = midY - data.last * scaleY;
    canvas.drawCircle(
      Offset(lastX, lastY),
      3.5,
      Paint()..color = data.last.abs() > threshold ? AppColors.ng : AppColors.ok,
    );
  }

  void _drawDashedH(Canvas canvas, double y, double width, Paint paint) {
    const dashLen = 5.0;
    const gapLen = 5.0;
    var x = 0.0;
    while (x < width) {
      canvas.drawLine(Offset(x, y), Offset(math.min(x + dashLen, width), y), paint);
      x += dashLen + gapLen;
    }
  }

  @override
  bool shouldRepaint(covariant _TrendPainter old) =>
      old.data != data || old.threshold != threshold;
}

/// 控制按钮区
class _ControlPanel extends StatelessWidget {
  final VoidCallback onToggle;
  final VoidCallback onConfirm;
  final VoidCallback onZero;
  final VoidCallback onThreshold;
  final VoidCallback onFinish;

  const _ControlPanel({
    required this.onToggle,
    required this.onConfirm,
    required this.onZero,
    required this.onThreshold,
    required this.onFinish,
  });

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        ValueListenableBuilder<bool>(
          valueListenable: AppCore.i.measuring,
          builder: (context, measuring, _) => SizedBox(
            height: 68,
            width: double.infinity,
            child: FilledButton.icon(
              onPressed: onToggle,
              style: FilledButton.styleFrom(
                backgroundColor:
                    measuring ? AppColors.ng : AppColors.ok,
                foregroundColor: Colors.white,
              ),
              icon: Icon(measuring ? Icons.pause : Icons.play_arrow),
              label: Text(
                measuring ? '停止测量' : '开始测量',
                style: const TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ),
        ),
        const SizedBox(height: 10),
        // 确认记录：只把按下的那一刻的读数记入报告，可多次按
        SizedBox(
          height: 64,
          width: double.infinity,
          child: FilledButton.icon(
            onPressed: onConfirm,
            style: FilledButton.styleFrom(
              backgroundColor: AppColors.accent,
              foregroundColor: Colors.white,
            ),
            icon: const Icon(Icons.check_circle_outline),
            label: const Text(
              '确认记录',
              style: TextStyle(
                fontSize: 18,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ),
        const SizedBox(height: 10),
        Row(
          children: [
            Expanded(
              child: SizedBox(
                height: 56,
                child: OutlinedButton.icon(
                  onPressed: onZero,
                  icon: const Icon(Icons.adjust, size: 20),
                  label: const Text('置零'),
                ),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: SizedBox(
                height: 56,
                child: OutlinedButton.icon(
                  onPressed: onThreshold,
                  icon: const Icon(Icons.tune, size: 20),
                  label: const Text('设阈值'),
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 10),
        Row(
          children: [
            ValueListenableBuilder<int>(
              valueListenable: AppCore.i.savedCount,
              builder: (_, n, __) => Text(
                '已记录 $n 条',
                style: const TextStyle(
                  fontSize: 13,
                  color: AppColors.textSub,
                ),
              ),
            ),
            const SizedBox(width: 12),
            ValueListenableBuilder<int>(
              valueListenable: AppCore.i.ngCount,
              builder: (_, n, __) => Text(
                '超差 $n',
                style: TextStyle(
                  fontSize: 13,
                  color: n > 0 ? AppColors.ng : AppColors.textSub,
                ),
              ),
            ),
            const Spacer(),
            TextButton.icon(
              onPressed: onFinish,
              icon: const Icon(Icons.description_outlined, size: 18),
              label: const Text('结束并出报告'),
            ),
          ],
        ),
      ],
    );
  }
}
