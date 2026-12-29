import 'package:flutter/material.dart';

import '../../core/app_core.dart';
import '../../core/platform_cap.dart';
import '../../core/theme.dart';
import '../../data/session_repo.dart';

/// P5 设置页
class SettingsPage extends StatefulWidget {
  const SettingsPage({super.key});

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  late final TextEditingController _threshold;
  late final TextEditingController _host;
  late final TextEditingController _port;
  late final TextEditingController _ssid;

  @override
  void initState() {
    super.initState();
    final c = AppCore.i;
    _threshold = TextEditingController(text: c.threshold.toStringAsFixed(3));
    _host = TextEditingController(text: c.host);
    _port = TextEditingController(text: '${c.port}');
    _ssid = TextEditingController(text: c.ssidPrefix);
  }

  @override
  void dispose() {
    _threshold.dispose();
    _host.dispose();
    _port.dispose();
    _ssid.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final th = double.tryParse(_threshold.text.trim());
    final port = int.tryParse(_port.text.trim());
    if (th == null || th <= 0) {
      _toast('阈值必须是大于 0 的数字');
      return;
    }
    if (port == null || port <= 0 || port > 65535) {
      _toast('端口号应在 1-65535 之间');
      return;
    }
    await AppCore.i.saveSettings(
      newThreshold: th,
      newHost: _host.text.trim(),
      newPort: port,
      newSsidPrefix: _ssid.text.trim(),
    );
    if (!mounted) return;
    _toast('已保存');
    Navigator.of(context).pop();
  }

  Future<void> _clearAll() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppColors.card,
        title: const Text('清空全部记录？'),
        content: const Text('所有检测记录和报告数据将被删除，无法恢复。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: AppColors.ng),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('确认清空'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    await SessionRepo.clearAll();
    if (!mounted) return;
    _toast('已清空');
  }

  void _toast(String msg) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('设置')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
        children: [
          _section('检测参数'),
          _field(
            _threshold,
            '报警阈值 (±mm)',
            hint: '默认 0.100',
            keyboard: const TextInputType.numberWithOptions(decimal: true),
          ),
          _section('设备连接'),
          _field(_ssid, '设备名称前缀', hint: 'ESP32C3 Dev Module'),
          const Padding(
            padding: EdgeInsets.only(top: 4, bottom: 8),
            child: Text(
              '同时用于 WiFi 热点名和蓝牙广播名，需与固件一致。',
              style: TextStyle(fontSize: 12, color: AppColors.textSub),
            ),
          ),
          _field(_host, '设备 IP', hint: '192.168.4.1'),
          _field(
            _port,
            '端口',
            hint: '8080',
            keyboard: TextInputType.number,
          ),
          const Padding(
            padding: EdgeInsets.only(top: 4, bottom: 8),
            child: Text(
              '端口必须与 ESP32-C3 固件里监听的端口一致，否则连不上。',
              style: TextStyle(fontSize: 12, color: AppColors.textSub),
            ),
          ),
          const SizedBox(height: 8),
          SizedBox(
            height: 54,
            child: FilledButton(
              onPressed: _save,
              child: const Text(
                '保存',
                style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
              ),
            ),
          ),
          const SizedBox(height: 28),
          _section('数据'),
          OutlinedButton.icon(
            onPressed: _clearAll,
            style: OutlinedButton.styleFrom(
              foregroundColor: AppColors.ng,
              side: BorderSide(color: AppColors.ng.withOpacity(0.5)),
            ),
            icon: const Icon(Icons.delete_outline, size: 18),
            label: const Text('清空全部检测记录'),
          ),
          const SizedBox(height: 28),
          _section('关于'),
          Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: AppColors.card,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: AppColors.line),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  PlatformCap.isWindows ? '阶差检测仪 电脑端' : '阶差检测仪 手机端',
                  style: const TextStyle(fontSize: 14),
                ),
                const SizedBox(height: 6),
                const Text(
                  '版本 1.0.0',
                  style: TextStyle(fontSize: 12, color: AppColors.textSub),
                ),
                const SizedBox(height: 10),
                const Text(
                  '适配设备：ESP32C3 Dev Module（2.4G WiFi 直连 / 蓝牙 BLE）',
                  style: TextStyle(fontSize: 12, color: AppColors.textSub),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _section(String title) => Padding(
        padding: const EdgeInsets.only(top: 12, bottom: 10),
        child: Text(
          title,
          style: const TextStyle(
            fontSize: 13,
            color: AppColors.textSub,
            letterSpacing: 1,
          ),
        ),
      );

  Widget _field(
    TextEditingController ctrl,
    String label, {
    String? hint,
    TextInputType? keyboard,
  }) =>
      Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: TextField(
          controller: ctrl,
          keyboardType: keyboard,
          decoration: InputDecoration(
            labelText: label,
            hintText: hint,
            filled: true,
            fillColor: AppColors.card,
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(10),
              borderSide: const BorderSide(color: AppColors.line),
            ),
            enabledBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(10),
              borderSide: const BorderSide(color: AppColors.line),
            ),
          ),
        ),
      );
}
