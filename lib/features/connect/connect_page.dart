import 'package:flutter/material.dart';

import '../../core/app_core.dart';
import '../../core/net/wifi_binder.dart';
import '../../core/platform_cap.dart';
import '../../core/theme.dart';
import '../measure/measure_page.dart';
import '../settings/settings_page.dart';

/// P1 连接页
class ConnectPage extends StatefulWidget {
  const ConnectPage({super.key});

  @override
  State<ConnectPage> createState() => _ConnectPageState();
}

class _ConnectPageState extends State<ConnectPage> {
  WifiInfo? _wifi;
  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _bootstrap();
  }

  Future<void> _bootstrap() async {
    await AppCore.i.loadSettings();
    await _refreshWifi();
  }

  Future<void> _refreshWifi() async {
    final info = await WifiBinder.current();
    if (!mounted) return;
    setState(() => _wifi = info);
  }

  Future<void> _onConnect() async {
    setState(() {
      _busy = true;
      _error = null;
    });

    final err = await AppCore.i.connectDevice();

    if (!mounted) return;
    setState(() {
      _busy = false;
      _error = err;
    });

    if (err != null) return;

    // 等握手包到达，拿到设备序列号
    await Future<void>.delayed(const Duration(milliseconds: 900));
    if (!mounted) return;
    await _askWorkOrderAndEnter();
  }

  /// 演示模式：不连设备，用本地模拟数据跑通全流程
  Future<void> _onDemo() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    await AppCore.i.startMock();
    if (!mounted) return;
    setState(() => _busy = false);
    await _askWorkOrderAndEnter();
  }

  /// 连上后必须先填工件编号和操作者，否则报告没有追溯信息
  Future<void> _askWorkOrderAndEnter() async {
    final woCtrl = TextEditingController();
    final opCtrl = TextEditingController();

    final ok = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppColors.card,
        title: const Text('填写检测信息'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: woCtrl,
              autofocus: true,
              decoration: const InputDecoration(
                labelText: '工件编号',
                hintText: '如 JC-2026-0012',
              ),
            ),
            const SizedBox(height: 16),
            TextField(
              controller: opCtrl,
              decoration: const InputDecoration(
                labelText: '操作者',
                hintText: '如 张三',
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('开始检测'),
          ),
        ],
      ),
    );

    if (ok != true) return;
    await AppCore.i.startSession(
      workOrder: woCtrl.text.trim().isEmpty ? '未填写' : woCtrl.text.trim(),
      operator: opCtrl.text.trim().isEmpty ? '未填写' : opCtrl.text.trim(),
    );

    if (!mounted) return;
    Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => const MeasurePage()),
    );
  }

  @override
  Widget build(BuildContext context) {
    final wifi = _wifi;
    final ssid = wifi?.ssid ?? '';
    final matched =
        wifi != null && wifi.looksLikeDevice(AppCore.i.ssidPrefix);
    final desktop = PlatformCap.isWindows;

    return Scaffold(
      appBar: AppBar(
        title: const Text('连接检测仪'),
        actions: [
          IconButton(
            tooltip: '设置',
            icon: const Icon(Icons.settings_outlined),
            onPressed: () async {
              await Navigator.of(context).pushNamed('/settings');
              await _bootstrap();
            },
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
        children: [
          Container(
            padding: const EdgeInsets.all(20),
            decoration: BoxDecoration(
              color: AppColors.card,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: AppColors.line),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(
                      matched
                          ? Icons.wifi
                          : (desktop ? Icons.wifi_find : Icons.wifi_off),
                      color: matched
                          ? AppColors.ok
                          : (desktop ? AppColors.textSub : AppColors.ng),
                    ),
                    const SizedBox(width: 10),
                    Text(
                      desktop ? '当前网络' : '当前 WiFi',
                      style: const TextStyle(
                        fontSize: 14,
                        color: AppColors.textSub,
                      ),
                    ),
                    const Spacer(),
                    TextButton(
                      onPressed: _refreshWifi,
                      child: const Text('刷新'),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                Text(
                  wifi == null
                      ? '读取中…'
                      : (ssid.isEmpty
                          ? (desktop ? '未检测到无线网络' : '未连接')
                          : ssid),
                  style: const TextStyle(
                    fontSize: 22,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  matched
                      ? '已连上设备热点，可以建立连接'
                      : (desktop
                          ? '请确认电脑已连上热点 ${AppCore.i.ssidPrefix}（2.4G）'
                          : '需要连上热点 ${AppCore.i.ssidPrefix}（2.4G）'),
                  style: TextStyle(
                    fontSize: 13,
                    color: matched ? AppColors.ok : AppColors.textSub,
                  ),
                ),
                if (!matched) ...[
                  const SizedBox(height: 12),
                  SizedBox(
                    width: double.infinity,
                    child: OutlinedButton.icon(
                      onPressed: WifiBinder.openSettings,
                      icon: const Icon(Icons.open_in_new, size: 18),
                      label: Text(
                        desktop ? '打开网络设置' : '去系统设置连接 WiFi',
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(height: 14),
          Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: AppColors.card,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: AppColors.line),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  '设备地址',
                  style: TextStyle(fontSize: 14, color: AppColors.textSub),
                ),
                const SizedBox(height: 8),
                Text(
                  '${AppCore.i.host}:${AppCore.i.port}',
                  style: const TextStyle(
                    fontSize: 18,
                    fontFamily: 'monospace',
                  ),
                ),
                const SizedBox(height: 6),
                const Text(
                  '报警阈值 ±0.100 mm',
                  style: TextStyle(fontSize: 13, color: AppColors.textSub),
                ),
              ],
            ),
          ),
          if (_error != null) ...[
            const SizedBox(height: 14),
            Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: AppColors.ng.withOpacity(0.12),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: AppColors.ng.withOpacity(0.4)),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Icon(Icons.error_outline,
                      color: AppColors.ng, size: 20),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      _error!,
                      style: const TextStyle(fontSize: 13, height: 1.5),
                    ),
                  ),
                ],
              ),
            ),
          ],
          const SizedBox(height: 24),
          SizedBox(
            height: 60,
            child: FilledButton(
              onPressed: _busy ? null : _onConnect,
              child: _busy
                  ? const SizedBox(
                      width: 22,
                      height: 22,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Text(
                      '连接设备',
                      style: TextStyle(
                        fontSize: 17,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
            ),
          ),
          const SizedBox(height: 12),
          SizedBox(
            height: 52,
            child: OutlinedButton.icon(
              onPressed: _busy ? null : _onDemo,
              icon: const Icon(Icons.science_outlined, size: 20),
              label: const Text(
                '演示模式（无需设备）',
                style: TextStyle(fontSize: 15),
              ),
            ),
          ),
          const SizedBox(height: 4),
          const Text(
            '用模拟数据跑通曲线、报警和报告，便于演示与培训。'
            '演示记录会标注为「演示数据」，不可用于验收。',
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 12,
              height: 1.5,
              color: AppColors.textSub,
            ),
          ),
          const SizedBox(height: 12),
          TextButton(
            onPressed: () =>
                Navigator.of(context).pushNamed('/records'),
            child: const Text('查看历史记录'),
          ),
        ],
      ),
    );
  }
}
