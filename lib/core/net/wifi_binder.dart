import 'package:flutter/services.dart';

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
class WifiBinder {
  static const MethodChannel _channel = MethodChannel('jc/wifi');

  /// 读取当前网络状态
  static Future<WifiInfo> current() async {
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

  /// 把本 App 的网络流量绑定到当前 WiFi（必须在建立 Socket 之前调用）
  static Future<bool> bind() async {
    try {
      return await _channel.invokeMethod<bool>('bindToWifi') ?? false;
    } catch (_) {
      return false;
    }
  }

  /// 解除绑定（断开设备后恢复系统默认路由）
  static Future<void> unbind() async {
    try {
      await _channel.invokeMethod<bool>('unbindNetwork');
    } catch (_) {
      // 忽略：部分机型不支持，不影响主流程
    }
  }

  /// 跳转系统 WiFi 设置页，方便用户手动连设备热点
  static Future<void> openSettings() async {
    try {
      await _channel.invokeMethod<bool>('openWifiSettings');
    } catch (_) {
      // 忽略
    }
  }
}
