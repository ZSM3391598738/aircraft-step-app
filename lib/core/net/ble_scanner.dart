import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';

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
  final BluetoothDevice device;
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
/// 权限走原生通道 jc/wifi 的 ensureBlePermissions：
/// 不引入 permission_handler 是为了不动 Windows 端构建
/// （它会带一个 Windows 原生插件，可能把已通过的电脑端构建弄红）。
class BleScanner {
  static const MethodChannel _ch = MethodChannel('jc/wifi');

  /// 权限 + 蓝牙开关都就绪才返回 ok
  static Future<BlePrep> prepare() async {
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

  static Future<void> startScan({
    Duration timeout = const Duration(seconds: 12),
  }) async {
    await FlutterBluePlus.stopScan();
    await FlutterBluePlus.startScan(
      timeout: timeout,
      androidUsesFineLocation: false,
      androidCheckLocationServices: false,
    );
  }

  static Stream<List<ScanResult>> get results => FlutterBluePlus.scanResults;
  static Stream<bool> get isScanning => FlutterBluePlus.isScanning;

  /// 扫描结果转成界面用的精简模型（过滤无名设备）
  static Stream<List<BleScanItem>> get items =>
      FlutterBluePlus.scanResults.map((rs) {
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

  static Future<void> stop() async {
    try {
      await FlutterBluePlus.stopScan();
    } catch (_) {
      // 忽略
    }
  }

  /// 打开本应用的系统设置页（权限被永久拒绝时用）
  static Future<void> openAppSettings() async {
    try {
      await _ch.invokeMethod<bool>('openAppSettings');
    } catch (_) {
      // 忽略
    }
  }
}
