import 'package:flutter/material.dart';

// 集中主题色：按当前 brightness 返回适配色，供各页面替换硬编码浅色，使暗色主题生效。
// 用法：ThemePalette.of(context).xxx。

class ThemePalette {
  ThemePalette(this.dark);
  final bool dark;

  static ThemePalette of(BuildContext context) =>
      ThemePalette(Theme.of(context).brightness == Brightness.dark);

  // 页面背景（聊天区/列表页底）。
  Color get scaffoldBg => dark ? const Color(0xFF121212) : const Color(0xFFF4F5FB);
  // 卡片/输入栏/列表行底。
  Color get surface => dark ? const Color(0xFF1E1E1E) : Colors.white;
  // 圆形图标按钮底 / 语音胶囊 idle 底（比 surface 亮一档，区分轮廓）。
  Color get chipBg => dark ? const Color(0xFF333333) : const Color(0xFFF3F4F6);
  // 主文字。
  Color get text => dark ? const Color(0xFFE5E7EB) : const Color(0xFF1F2937);
  // 次文字（副标题）。
  Color get subText => dark ? const Color(0xFF9CA3AF) : Colors.grey.shade500;
  // 分隔线。
  Color get divider => dark ? const Color(0xFF2A2A2A) : const Color(0xFFEEEEEE);
  // 输入框边框。
  Color get border => dark ? const Color(0xFF3A3A3A) : const Color(0xFFE5E7EB);
  // 占位/禁用文字。
  Color get hintText => dark ? const Color(0xFF6B7280) : const Color(0xFF9CA3AF);
  // 头像占位底。
  Color get avatarPlaceholder => dark ? const Color(0xFF2A2A2A) : Colors.grey.shade200;
  // 列表分组标题底。
  Color get sectionHeaderBg => dark ? const Color(0xFF181818) : const Color(0xFFF7F7FB);
  // 卡片阴影。
  Color get cardShadow => dark ? Colors.black.withValues(alpha: 0.3) : Colors.black.withValues(alpha: 0.05);
  // markdown inline code 背景。
  Color get inlineCodeBg => dark ? const Color(0xFF2A2A2A) : const Color(0xFFF1F2F6);
  // markdown 表格边框。
  Color get tableBorder => dark ? const Color(0xFF3A3A3A) : const Color(0xFFD1D5DB);
}
