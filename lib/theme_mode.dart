import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

// 全局主题模式（亮/暗/跟随系统），持久化 SharedPreferences，默认跟随系统。
// 设置页改 notifier.value，CockpitMobileApp 监听重建 MaterialApp.themeMode。
const String _kThemeMode = 'ckmob_theme_mode';

final ValueNotifier<ThemeMode> themeModeNotifier = ValueNotifier<ThemeMode>(ThemeMode.system);

Future<void> initThemeMode() async {
  final sp = await SharedPreferences.getInstance();
  themeModeNotifier.value = _decode(sp.getString(_kThemeMode));
}

Future<void> setThemeMode(ThemeMode mode) async {
  themeModeNotifier.value = mode;
  final sp = await SharedPreferences.getInstance();
  await sp.setString(_kThemeMode, _encode(mode));
}

String _encode(ThemeMode m) {
  switch (m) {
    case ThemeMode.light: return 'light';
    case ThemeMode.dark: return 'dark';
    case ThemeMode.system: return 'system';
  }
}

ThemeMode _decode(String? s) {
  switch (s) {
    case 'light': return ThemeMode.light;
    case 'dark': return ThemeMode.dark;
    default: return ThemeMode.system;
  }
}
