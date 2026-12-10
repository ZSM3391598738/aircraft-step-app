import 'package:flutter/material.dart';

import 'core/app_core.dart';
import 'core/theme.dart';
import 'features/connect/connect_page.dart';
import 'features/records/records_page.dart';
import 'features/settings/settings_page.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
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
      home: const ConnectPage(),
      routes: {
        '/records': (_) => const RecordsPage(),
        '/settings': (_) => const SettingsPage(),
      },
    );
  }
}
