import 'dart:async';

import 'package:flutter/material.dart';

import '../../core/app_core.dart';
import '../../core/net/ble_scanner.dart';
import '../../core/net/wifi_binder.dart';
import '../../core/platform_cap.dart';
import '../../core/theme.dart';
import '../measure/measure_page.dart';
import '../settings/settings_page.dart';

/// P1 连接页
///
/// 支持两种连接方式（手机端 / Windows 电脑端一致）：WiFi 热点直连 / 蓝牙 BLE。
class ConnectPage extends StatefulWidget {
  const ConnectPage({super.key});

  @override
  State<ConnectPage> createState() => _ConnectPageState();
}

class _ConnectPageState extends State<ConnectPage> {
  WifiInfo? _wifi;
  bool _busy = false;
  String? _error;

  /// 0 = WiFi，1 = 蓝牙
  int _mode = 0;

  bool _scanning = false;
  List<BleScanItem> _bleItems = const [];
  String? _bleError;
  bool _bleOpenSettings = false;
  StreamSubscription<List<BleScanItem>>? _scanItemsSub;
  StreamSubscription<bool>? _scanStateSub;

  @override
  void initState() {
    super.initState();
    _bootstrap();
  }

  @override
  void dispose() {
    _scanItemsSub?.cancel();
    _scanStateSub?.cancel();
    if (_scanning) {
      BleScanner.stop();
    }
    super.dispose();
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

  // ── WiFi 连接 ──────────────────────────────────────────────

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

  // ── 蓝牙扫描与连接 ─────────────────────────────────────────

  Future<void> _startScan() async {
    setState(() {
      _bleError = null;
      _bleOpenSettings = false;
      _busy = true;
      _bleItems = const [];
    });

    final prep = await BleScanner.prepare();
    if (!mounted) return;
    if (!prep.ok) {
      setState(() {
        _busy = false;
        _bleError = prep.message;
        _bleOpenSettings = prep.openSettings;
      });
      return;
    }

    await _scanItemsSub?.cancel();
    await _scanStateSub?.cancel();

    _scanItemsSub = BleScanner.items.listen((items) {
      if (!mounted) return;
      final list = List<BleScanItem>.from(items);
      final prefix = AppCore.i.ssidPrefix;
      list.sort((a, b) {
        final am = a.matchesPrefix(prefix) ? 0 : 1;
        final bm = b.matchesPrefix(prefix) ? 0 : 1;
        if (am != bm) return am - bm;
        return b.rssi.compareTo(a.rssi);
      });
      setState(() => _bleItems = list);
    });

    _scanStateSub = BleScanner.isScanning.listen((v) {
      if (!mounted) return;
      setState(() => _scanning = v);
    });

    try {
      await BleScanner.startScan(timeout: const Duration(seconds: 12));
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _scanning = false;
        _bleError = PlatformCap.isWindows
            ? '扫描失败：$e。请确认电脑蓝牙已打开'
            : '扫描失败：$e。请确认手机蓝牙已打开并已授予权限';
      });
      return;
    }
    if (mounted) setState(() => _busy = false);
  }

  Future<void> _stopScan() async {
    await BleScanner.stop();
    if (!mounted) return;
    setState(() => _scanning = false);
  }

  Future<void> _onBleTap(BleScanItem item) async {
    if (_busy) return;
    await _stopScan();
    setState(() {
      _busy = true;
      _error = null;
      _bleError = null;
    });

    final err = await AppCore.i.connectBle(item.device);

    if (!mounted) return;
    setState(() {
      _busy = false;
      _error = err;
    });
    if (err != null) return;

    await Future<void>.delayed(const Duration(milliseconds: 700));
    if (!mounted) return;
    await _askWorkOrderAndEnter();
  }

  Future<void> _switchMode(int m) async {
    if (m == _mode) return;
    if (_scanning) await _stopScan();
    if (!mounted) return;
    setState(() {
      _mode = m;
      _error = null;
      _bleError = null;
      _bleOpenSettings = false;
    });
  }

  /// 演示模式：不连设备，用本地模拟数据跑通全流程
  Future<void> _onDemo() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    if (_scanning) await _stopScan();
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

  // ── 界面 ──────────────────────────────────────────────────

  Widget _modeToggle() {
    return SegmentedButton<int>(
      segments: const [
        ButtonSegment(
          value: 0,
          icon: Icon(Icons.wifi, size: 18),
          label: Text('WiFi 直连'),
        ),
        ButtonSegment(
          value: 1,
          icon: Icon(Icons.bluetooth, size: 18),
          label: Text('蓝牙 BLE'),
        ),
      ],
      selected: {_mode},
      showSelectedIcon: false,
      onSelectionChanged: (s) => _switchMode(s.first),
    );
  }

  Widget _card({required Widget child}) {
    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: AppColors.card,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: AppColors.line),
      ),
      child: child,
    );
  }

  Widget _wifiCard() {
    final wifi = _wifi;
    final ssid = wifi?.ssid ?? '';
    final matched =
        wifi != null && wifi.looksLikeDevice(AppCore.i.ssidPrefix);
    final desktop = PlatformCap.isWindows;

    return _card(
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
                style: const TextStyle(fontSize: 14, color: AppColors.textSub),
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
                label: Text(desktop ? '打开网络设置' : '去系统设置连接 WiFi'),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _bleCard() {
    final prefix = AppCore.i.ssidPrefix;
    final matchedCount =
        _bleItems.where((e) => e.matchesPrefix(prefix)).length;
    final String status;
    if (_busy && _scanning == false && _bleItems.isEmpty) {
      status = '准备中…';
    } else if (_scanning) {
      status = _bleItems.isEmpty
          ? '正在扫描蓝牙设备…'
          : '已发现 ${_bleItems.length} 台（匹配 $matchedCount 台）';
    } else if (_bleItems.isNotEmpty) {
      status = '发现 ${_bleItems.length} 台（匹配 $matchedCount 台）';
    } else {
      status = '未扫描';
    }

    return _card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                _scanning ? Icons.bluetooth_searching : Icons.bluetooth,
                color: _bleItems.any((e) => e.matchesPrefix(prefix))
                    ? AppColors.ok
                    : AppColors.textSub,
              ),
              const SizedBox(width: 10),
              const Text(
                '蓝牙（BLE）',
                style: TextStyle(fontSize: 14, color: AppColors.textSub),
              ),
              const Spacer(),
              if (_scanning)
                const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            status,
            style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 8),
          Text(
            '请先打开${PlatformCap.isWindows ? '电脑' : '手机'}蓝牙。'
            '设备广播名以 ${AppCore.i.ssidPrefix} 开头，'
            '点列表里的设备即可连接。',
            style: const TextStyle(fontSize: 13, color: AppColors.textSub),
          ),
          if (_bleError != null) ...[
            const SizedBox(height: 12),
            Text(
              _bleError!,
              style: const TextStyle(fontSize: 13, color: AppColors.ng),
            ),
            if (_bleOpenSettings) ...[
              const SizedBox(height: 10),
              SizedBox(
                width: double.infinity,
                child: OutlinedButton.icon(
                  onPressed: BleScanner.openAppSettings,
                  icon: const Icon(Icons.open_in_new, size: 18),
                  label: const Text('去系统设置授权'),
                ),
              ),
            ],
          ],
        ],
      ),
    );
  }

  Widget _bleListCard() {
    if (_bleItems.isEmpty) return const SizedBox.shrink();
    final prefix = AppCore.i.ssidPrefix;
    return _card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            '附近的蓝牙设备',
            style: TextStyle(fontSize: 14, color: AppColors.textSub),
          ),
          const SizedBox(height: 6),
          for (final it in _bleItems)
            InkWell(
              borderRadius: BorderRadius.circular(10),
              onTap: _busy ? null : () => _onBleTap(it),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 10),
                child: Row(
                  children: [
                    Icon(
                      Icons.bluetooth,
                      size: 20,
                      color: it.matchesPrefix(prefix)
                          ? AppColors.ok
                          : AppColors.textSub,
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Flexible(
                                child: Text(
                                  it.name,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    fontSize: 16,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                              if (it.matchesPrefix(prefix)) ...[
                                const SizedBox(width: 8),
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 6,
                                    vertical: 2,
                                  ),
                                  decoration: BoxDecoration(
                                    color: AppColors.ok.withOpacity(0.15),
                                    borderRadius: BorderRadius.circular(6),
                                  ),
                                  child: const Text(
                                    '检测仪',
                                    style: TextStyle(
                                      fontSize: 11,
                                      color: AppColors.ok,
                                    ),
                                  ),
                                ),
                              ],
                            ],
                          ),
                          const SizedBox(height: 2),
                          Text(
                            '${it.id}  ·  信号 ${it.rssi} dBm',
                            style: const TextStyle(
                              fontSize: 11,
                              color: AppColors.textSub,
                              fontFamily: 'monospace',
                            ),
                          ),
                        ],
                      ),
                    ),
                    const Icon(
                      Icons.chevron_right,
                      color: AppColors.textSub,
                    ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _addressCard(bool bleMode) {
    return _card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            bleMode ? '蓝牙设备' : '设备地址',
            style: const TextStyle(fontSize: 14, color: AppColors.textSub),
          ),
          const SizedBox(height: 8),
          Text(
            bleMode
                ? '${AppCore.i.ssidPrefix}（BLE）'
                : '${AppCore.i.host}:${AppCore.i.port}',
            style: const TextStyle(fontSize: 18, fontFamily: 'monospace'),
          ),
          const SizedBox(height: 6),
          Text(
            bleMode
                ? 'GATT 服务 6E400001 · 写 6E400002 · 通知 6E400003'
                : '报警阈值 ±${AppCore.i.threshold.toStringAsFixed(3)} mm',
            style: const TextStyle(fontSize: 13, color: AppColors.textSub),
          ),
        ],
      ),
    );
  }

  Widget _errorBox() {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: AppColors.ng.withOpacity(0.12),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppColors.ng.withOpacity(0.4)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Icon(Icons.error_outline, color: AppColors.ng, size: 20),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              _error!,
              style: const TextStyle(fontSize: 13, height: 1.5),
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final bleMode = _mode == 1;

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
          _modeToggle(),
          const SizedBox(height: 14),
          if (bleMode) _bleCard() else _wifiCard(),
          if (bleMode && _bleItems.isNotEmpty) ...[
            const SizedBox(height: 14),
            _bleListCard(),
          ],
          const SizedBox(height: 14),
          _addressCard(bleMode),
          if (_error != null) ...[
            const SizedBox(height: 14),
            _errorBox(),
          ],
          const SizedBox(height: 24),
          if (!bleMode)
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
            )
          else
            SizedBox(
              height: 60,
              child: FilledButton.icon(
                onPressed: _busy
                    ? null
                    : (_scanning ? _stopScan : _startScan),
                icon: Icon(
                  _scanning ? Icons.stop : Icons.bluetooth_searching,
                  size: 22,
                ),
                label: Text(
                  _scanning
                      ? '停止扫描'
                      : (_bleItems.isEmpty ? '扫描蓝牙设备' : '重新扫描'),
                  style: const TextStyle(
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
            onPressed: () => Navigator.of(context).pushNamed('/records'),
            child: const Text('查看历史记录'),
          ),
        ],
      ),
    );
  }
}
