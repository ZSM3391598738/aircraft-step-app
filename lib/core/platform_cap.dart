import 'dart:io';

import 'package:flutter/foundation.dart';

/// 平台能力判断
///
/// 同一套业务代码同时跑安卓手机和 Windows 电脑，
/// 平台差异只集中在三处，其余全部复用：
/// 1. 网络绑定：安卓连无网热点会被系统切回移动数据，必须绑定进程网络；Windows 不存在此问题。
/// 2. 数据库驱动：安卓走系统 SQLite 插件，Windows 必须换成 FFI 实现。
/// 3. 文件落盘：手机写沙盒目录再分享，电脑直接写「文档」文件夹并打开资源管理器。
class PlatformCap {
  const PlatformCap._();

  /// 是否为桌面端（Windows / macOS / Linux）
  static bool get isDesktop =>
      !kIsWeb && (Platform.isWindows || Platform.isLinux || Platform.isMacOS);

  /// 是否为 Windows
  static bool get isWindows => !kIsWeb && Platform.isWindows;

  /// 是否为安卓
  static bool get isAndroid => !kIsWeb && Platform.isAndroid;
}
