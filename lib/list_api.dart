import 'dart:async';
import 'package:shared_preferences/shared_preferences.dart';

import 'agent_api.dart';
import 'main.dart';
import 'site_auth.dart';

/// 列表页（员工/群/项目）取 AgentApi 的统一入口。
/// 隧道模式（Keystore 有 controlUrl）下必须走 tsnet 本地转发（127.0.0.1:forwardPort），
/// 不能用配网码下发的 LAN host:port（蜂窝下 LAN IP 不可达 → timeout）。
/// 聊天页此刻可能尚未连上隧道，故隧道模式下轮询等待转发就绪，不回退 LAN。
/// 非隧道模式（无 controlUrl）才回退 SharedPreferences 里的 LAN host:port。
Future<AgentApi?> resolveListApi(DevicePageState? Function()? host) async {
  // 1. 聊天页已连上隧道转发：直接用其 live api。
  final live = host?.call()?.publicApiLive();
  if (live != null && live.configured) return live;

  // 2. 判断是否隧道模式（独立读 Keystore，不依赖聊天页时序）。
  bool tunnel = false;
  try {
    final (ctl, _) = await SiteAuth().selfHostCreds();
    tunnel = ctl.trim().isNotEmpty;
  } catch (_) {}

  if (tunnel) {
    // 隧道模式：轮询等聊天页连上转发（最多 ~12s），不回退 LAN。
    for (var i = 0; i < 24; i++) {
      await Future.delayed(const Duration(milliseconds: 500));
      final a = host?.call()?.publicApiLive();
      if (a != null && a.configured) return a;
    }
    return null; // 隧道未就绪：交调用方显示「连接中/重试」，不用 LAN。
  }

  // 3. 非隧道（纯局域网）：回退 SharedPreferences 的 LAN host:port。
  final sp = await SharedPreferences.getInstance();
  final id = sp.getString('id') ?? '';
  final token = sp.getString('token') ?? '';
  final hostStr = sp.getString('host') ?? '';
  final port = int.tryParse(sp.getString('port') ?? '31003') ?? 31003;
  final api = AgentApi(host: hostStr, port: port, deviceId: id, token: token);
  return api.configured ? api : null;
}
