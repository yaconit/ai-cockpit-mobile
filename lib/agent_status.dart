import 'package:flutter/material.dart';

/// 员工运行态徽标（顶部卡片与切换列表共用，避免两处口径分叉）。
/// running→(运行中, 绿)，idle→(空闲, 灰)，其余（空/未知）→ null 不显示。
(String, Color)? agentRunBadge(String status) {
  final s = status.trim().toLowerCase();
  if (s != 'running' && s != 'idle') return null;
  final running = s == 'running';
  return (
    running ? '运行中' : '空闲',
    running ? const Color(0xFF10B981) : Colors.grey.shade400,
  );
}
