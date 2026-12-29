import 'package:win_ble/win_ble.dart' as wb;
import 'package:win_ble/win_file.dart';

/// Windows 端蓝牙桥程序的初始化（全局只做一次）
///
/// win_ble 的机制：把包内自带的 BLEServer.exe 释放到临时目录并常驻运行，
/// Dart 侧通过标准输入/输出和它收发 JSON。重复 initialize 会抛
/// "WinBle is already initialized"，这里统一兜住，供扫描页和连接通道共用。
bool _ready = false;

Future<void> ensureWinBleReady() async {
  if (_ready) return;
  try {
    await wb.WinBle.initialize(serverPath: await WinServer.path());
    _ready = true;
  } catch (e) {
    // 已经初始化过（例如热重启后静态变量被重置而进程仍在）视为就绪
    if (e.toString().contains('already initialized')) {
      _ready = true;
      return;
    }
    rethrow;
  }
}
