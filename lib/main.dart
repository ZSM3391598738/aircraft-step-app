import 'package:flutter/material.dart';
import 'package:sqflite/sqflite.dart' as sqflite;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'core/app_core.dart';
import 'core/platform_cap.dart';
import 'core/theme.dart';
import 'features/connect/connect_page.dart';
import 'features/records/records_page.dart';
import 'features/settings/settings_page.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();

  // 桌面端必须先切换 SQLite 实现：
  // 安卓/iOS 用系统自带驱动（原生插件），Windows 没有这个插件，
  // 不换成 FFI 的话，第一次 openDatabase 就会抛 MissingPluginException。
  if (PlatformCap.isDesktop) {
    sqfliteFfiInit();
    sqflite.databaseFactory = databaseFactoryFfi;
  }

  AppCore.i.init();
  runApp(const StepDetectorApp());
}

class StepDetectorApp extends StatelessWidget {
  const StepDetectorApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: '阶差检测',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        useMaterial3: true,
        brightness: Brightness.dark,
        scaffoldBackgroundColor: AppColors.bg,
        colorScheme: ColorScheme.fromSeed(
          seedColor: AppColors.accent,
          brightness: Brightness.dark,
        ),
        appBarTheme: const AppBarTheme(
          backgroundColor: AppColors.bg,
          elevation: 0,
          centerTitle: false,
        ),
        snackBarTheme: const SnackBarThemeData(
          behavior: SnackBarBehavior.floating,
        ),
      ),
      // 电脑端窗口比手机宽得多，内容不限宽会被拉成一条，按钮间距也会失控。
      // 这里统一居中并限制最大宽度，界面观感与手机端一致。
      builder: (context, child) {
        if (!PlatformCap.isDesktop) return child ?? const SizedBox.shrink();
        return ColoredBox(
          color: AppColors.bg,
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 820),
              child: child ?? const SizedBox.shrink(),
            ),
          ),
        );
      },
      home: const ConnectPage(),
      routes: {
        '/records': (_) => const RecordsPage(),
        '/settings': (_) => const SettingsPage(),
      },
    );
  }
}
