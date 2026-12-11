import 'dart:io';

import 'package:flutter/services.dart';

import '../platform_cap.dart';

/// 当前 WiFi 信息快照
class WifiInfo {
  final String ssid;
  final bool isWifi;
  final bool hasInternet;

  const WifiInfo({
    required this.ssid,
    required this.isWifi,
    required this.hasInternet,
  });

  /// 是否是检测仪的热点（ESP32-C3 默认以 ESP32 开头）
  bool looksLikeDevice(String expectedPrefix) =>
      isWifi && ssid.toUpperCase().startsWith(expectedPrefix.toUpperCase());
}

/// 安卓 WiFi 处理桥接
///
/// 为什么需要原生代码：
/// 安卓在连上"没有互联网"的热点后，会认为该 WiFi 不可用，
/// 默认把数据流量切回 4G/5G，导致 App 与 ESP32-C3 的连接中断。
/// 必须通过 ConnectivityManager.bindProcessToNetwork() 把本进程
/// 强制绑定到 WiFi 网络，才能稳定通信。这是纯 Dart 做不到的。
///
/// Windows 端的差异：
/// 电脑连上没有互联网的热点后不会切换路由，也无需绑定进程网络，
/// 因此 bind() 直接返回成功；SSID 通过 netsh 读取，仅用于界面提示，
/// 读不到也不影响连接（精简系统或 WLAN 服务未启动时会读不到）。
class WifiBinder {
  static const MethodChannel _channel = MethodChannel('jc/wifi');

  /// 读取当前网络状态
  static Future<WifiInfo> current() async {
    if (PlatformCap.isWindows) {
      final ssid = await _windowsSsid();
      return WifiInfo(ssid: ssid, isWifi: true, hasInternet: false);
    }
    try {
      final r = await _channel.invokeMapMethod<String, dynamic>('getWifiInfo');
      return WifiInfo(
        ssid: (r?['ssid'] as String?) ?? '',
        isWifi: (r?['isWifi'] as bool?) ?? false,
        hasInternet: (r?['hasInternet'] as bool?) ?? false,
      );
    } catch (_) {
      return const WifiInfo(ssid: '', isWifi: false, hasInternet: false);
    }
  }

  /// 用 netsh 读取当前无线 SSID
  ///
  /// 中英文系统输出的字段名都是 "SSID"，可直接按行匹配；
  /// 必须排除 "BSSID"，否则会读到 MAC 地址。
  static Future<String> _windowsSsid() async {
    try {
      final r = await Process.run(
        'netsh',
        ['wlan', 'show', 'interfaces'],
        runInShell: true,
      );
      final text = '${r.stdout}';
      for (final raw in text.split('\n')) {
        final line = raw.trim();
        if (!line.startsWith('SSID')) continue;
        if (line.startsWith('BSSID')) continue;
        final idx = line.indexOf(':');
        if (idx < 0) continue;
        final v = line.substring(idx + 1).trim();
        if (v.isNotEmpty) return v;
      }
    } catch (_) {
      // 读不到就当未知，不阻塞连接流程
    }
    return '';
  }

  /// 把本 App 的网络流量绑定到当前 WiFi（必须在建立 Socket 之前调用）
  static Future<bool> bind() async {
    if (PlatformCap.isDesktop) {
      // 桌面系统没有"连上无网 WiFi 就切回移动数据"的行为，无需绑定
      return true;
    }
    try {
      return await _channel.invokeMethod<bool>('bindToWifi') ?? false;
    } catch (_) {
      return false;
    }
  }

  /// 解除绑定（断开设备后恢复系统默认路由）
  static Future<void> unbind() async {
    if (PlatformCap.isDesktop) return;
    try {
      await _channel.invokeMethod<bool>('unbindNetwork');
    } catch (_) {
      // 忽略：部分机型不支持，不影响主流程
    }
  }

  /// 打开系统的网络设置页，方便用户手动连设备热点
  static Future<void> openSettings() async {
    if (PlatformCap.isWindows) {
      try {
        await Process.run(
          'cmd',
          ['/c', 'start', '', 'ms-settings:network-wifi'],
          runInShell: true,
        );
      } catch (_) {
        // 忽略
      }
      return;
    }
    try {
      await _channel.invokeMethod<bool>('openWifiSettings');
    } catch (_) {
      // 忽略
    }
  }
}
