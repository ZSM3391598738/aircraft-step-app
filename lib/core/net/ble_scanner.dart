import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'package:win_ble/win_ble.dart' as wb;

import '../platform_cap.dart';
import 'win_ble_bootstrap.dart';

/// 蓝牙准备结果：权限与适配器状态
class BlePrep {
  final bool ok;
  final String message;

  /// 是否引导用户去系统设置（权限被永久拒绝时）
  final bool openSettings;

  const BlePrep({required this.ok, this.message = '', this.openSettings = false});
}

/// 蓝牙扫描结果（界面展示用，避免页面直接依赖 BLE 插件的数据结构）
class BleScanItem {
  /// 设备句柄：安卓为 flutter_blue_plus 的 BluetoothDevice，
  /// Windows 为蓝牙地址字符串（如 aa:bb:cc:dd:ee:ff）。
  final Object device;
  final String name;
  final String id;
  final int rssi;

  const BleScanItem({
    required this.device,
    required this.name,
    required this.id,
    required this.rssi,
  });

  /// 名称是否匹配设备前缀（ESP32-C3 固件广播名）
  bool matchesPrefix(String prefix) =>
      prefix.isNotEmpty && name.toUpperCase().startsWith(prefix.toUpperCase());
}

/// 蓝牙（BLE）扫描与权限
///
/// 双端实现：
/// - 安卓：flutter_blue_plus，权限走原生通道 jc/wifi 的 ensureBlePermissions
///   （不引入 permission_handler 是为了不动 Windows 端构建）；
/// - Windows：win_ble（自带 WinRT 桥），无需额外权限。
class BleScanner {
  static const MethodChannel _ch = MethodChannel('jc/wifi');

  // ── Windows 扫描状态（win_ble 只给单个设备流，这里聚合成列表）──
  static final StreamController<List<BleScanItem>> _winItemsCtrl =
      StreamController<List<BleScanItem>>.broadcast();
  static final StreamController<bool> _winScanCtrl =
      StreamController<bool>.broadcast();
  static StreamSubscription<wb.BleDevice>? _winSub;
  static Timer? _winScanTimer;
  static final Map<String, BleScanItem> _winMap = <String, BleScanItem>{};

  /// 权限 + 蓝牙开关都就绪才返回 ok
  static Future<BlePrep> prepare() async {
    if (PlatformCap.isWindows) return _prepareWindows();

    if (Platform.isAndroid) {
      try {
        final r = await _ch.invokeMapMethod<String, dynamic>('ensureBlePermissions');
        final granted = r?['granted'] as bool? ?? false;
        final permanent = r?['permanent'] as bool? ?? false;
        if (!granted) {
          return BlePrep(
            ok: false,
            openSettings: permanent,
            message: permanent
                ? '蓝牙权限已被关闭。请到「系统设置 → 应用 → 阶差检测 → 权限」开启「附近的设备」后重试。'
                : '需要「附近的设备」权限才能扫描蓝牙设备，请点允许后重试。',
          );
        }
      } catch (_) {
        // 原生通道不可用时不直接拦，后面的扫描调用会再报错
      }
    }

    try {
      final supported = await FlutterBluePlus.isSupported;
      if (!supported) {
        return const BlePrep(ok: false, message: '这台设备不支持低功耗蓝牙（BLE）');
      }
    } catch (_) {
      return const BlePrep(ok: false, message: '蓝牙模块不可用，请确认系统蓝牙正常');
    }

    try {
      final st = await FlutterBluePlus.adapterState
          .first
          .timeout(const Duration(seconds: 4));
      if (st != BluetoothAdapterState.on) {
        if (st == BluetoothAdapterState.off ||
            st == BluetoothAdapterState.turningOff) {
          return const BlePrep(ok: false, message: '手机蓝牙没开，请打开蓝牙后重试');
        }
        if (st == BluetoothAdapterState.unauthorized) {
          return const BlePrep(
            ok: false,
            message: '系统未授权访问蓝牙，请检查系统权限',
            openSettings: true,
          );
        }
        return BlePrep(ok: false, message: '蓝牙当前不可用（$st）');
      }
    } catch (_) {
      // 读不到状态不直接拦，交给扫描结果兜底
    }
    return const BlePrep(ok: true);
  }

  /// Windows：启动蓝牙桥并检查系统蓝牙开关
  static Future<BlePrep> _prepareWindows() async {
    try {
      await ensureWinBleReady();
    } catch (e) {
      return BlePrep(ok: false, message: '蓝牙服务启动失败：$e');
    }
    try {
      final st = await wb.WinBle.getBluetoothState();
      if (st == wb.BleState.Off || st == wb.BleState.Disabled) {
        return const BlePrep(
          ok: false,
          message: '电脑蓝牙没开，请在「设置 → 蓝牙和其他设备」打开蓝牙后重试',
        );
      }
      if (st == wb.BleState.Unsupported) {
        return const BlePrep(ok: false, message: '这台电脑不支持低功耗蓝牙（BLE）');
      }
    } catch (e) {
      return BlePrep(ok: false, message: '读取蓝牙状态失败：$e');
    }
    return const BlePrep(ok: true);
  }

  static Future<void> startScan({
    Duration timeout = const Duration(seconds: 12),
  }) async {
    if (PlatformCap.isWindows) {
      await _winStartScan(timeout);
      return;
    }
    await FlutterBluePlus.stopScan();
    await FlutterBluePlus.startScan(
      timeout: timeout,
      androidUsesFineLocation: false,
      androidCheckLocationServices: false,
    );
  }

  static Future<void> _winStartScan(Duration timeout) async {
    await ensureWinBleReady();
    _winScanTimer?.cancel();
    await _winSub?.cancel();
    _winMap.clear();
    _winItemsCtrl.add(const <BleScanItem>[]);

    _winSub = wb.WinBle.scanStream.listen(
      (d) {
        final rawName = d.name.trim();
        // 未广播名称的包跳过（等带扫描响应的那一包；和安卓端过滤无名设备一致）
        if (rawName.isEmpty || rawName == 'N/A') return;
        final addr = d.address.trim();
        if (addr.isEmpty) return;
        final rssi = int.tryParse(d.rssi) ?? -127;
        _winMap[addr] = BleScanItem(
          device: addr,
          name: rawName,
          id: addr,
          rssi: rssi,
        );
        _winItemsCtrl.add(_winMap.values.toList(growable: false));
      },
      onError: (_) {
        // 单包异常不影响继续扫描
      },
      cancelOnError: false,
    );

    wb.WinBle.startScanning();
    if (!_winScanCtrl.isClosed) _winScanCtrl.add(true);
    _winScanTimer = Timer(timeout, () {
      stop();
    });
  }

  static Stream<List<ScanResult>> get results => FlutterBluePlus.scanResults;

  static Stream<bool> get isScanning =>
      PlatformCap.isWindows ? _winScanCtrl.stream : FlutterBluePlus.isScanning;

  /// 扫描结果转成界面用的精简模型（过滤无名设备）
  static Stream<List<BleScanItem>> get items {
    if (PlatformCap.isWindows) return _winItemsCtrl.stream;
    return FlutterBluePlus.scanResults.map((rs) {
      final out = <BleScanItem>[];
      for (final r in rs) {
        var n = r.advertisementData.advName;
        if (n.isEmpty) n = r.device.platformName;
        if (n.isEmpty) continue;
        out.add(BleScanItem(
          device: r.device,
          name: n,
          id: r.device.remoteId.str,
          rssi: r.rssi,
        ));
      }
      return out;
    });
  }

  static Future<void> stop() async {
    if (PlatformCap.isWindows) {
      _winScanTimer?.cancel();
      _winScanTimer = null;
      try {
        wb.WinBle.stopScanning();
      } catch (_) {
        // 忽略
      }
      await _winSub?.cancel();
      _winSub = null;
      if (!_winScanCtrl.isClosed) _winScanCtrl.add(false);
      return;
    }
    try {
      await FlutterBluePlus.stopScan();
    } catch (_) {
      // 忽略
    }
  }

  /// 打开本应用的系统设置页（权限被永久拒绝时用；Windows 无需授权，不会走到这里）
  static Future<void> openAppSettings() async {
    if (PlatformCap.isWindows) {
      try {
        await Process.start('cmd', ['/c', 'start', 'ms-settings:bluetooth']);
      } catch (_) {
        // 忽略
      }
      return;
    }
    try {
      await _ch.invokeMethod<bool>('openAppSettings');
    } catch (_) {
      // 忽略
    }
  }
}
