import 'package:flutter/material.dart';

/// 员工运行态徽标（顶部卡片与切换列表共用，避免两处口径分叉）。
/// running→(运行中, 绿)，idle→(空闲, 灰)，aborted→(已终止, 红)，error/failed→(异常, 橙)，其余（空/archived/未知）→ null 不显示。
(String, Color)? agentRunBadge(String status) {
  final s = status.trim().toLowerCase();
  switch (s) {
    case 'running':
      return ('运行中', const Color(0xFF10B981));
    case 'idle':
      return ('空闲', Colors.grey.shade400);
    case 'aborted':
      return ('已终止', const Color(0xFFE53935));
    case 'error':
    case 'failed':
      return ('异常', const Color(0xFFF59E0B));
    default:
      return null;
  }
}
