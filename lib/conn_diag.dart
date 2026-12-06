import 'dart:async';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/material.dart';

const kSeed = Color(0xFF4F46E5);

enum Phase { offline, connecting, thinking, speaking, listening, online }

/// 连接链路诊断日志缓冲（带 HH:MM:SS 时间戳，超 200 行裁头）。
class ConnLog {
  final List<String> lines = [];
  void add(String s) {
    final t = DateTime.now();
    String p(int n) => n.toString().padLeft(2, '0');
    lines.add('${p(t.hour)}:${p(t.minute)}:${p(t.second)} $s');
    if (lines.length > 200) lines.removeAt(0);
    debugPrint('[CONNLOG] $s');
  }

  // 最近 N 条（供未连接页诊断浮层显示）。
  List<String> recent(int n) => lines.length <= n ? List.of(lines) : lines.sublist(lines.length - n);
}

/// 网络切换监听（WiFi↔蜂窝）→ 触发重连。过滤 ConnectivityResult.vpn：
/// tsnet/VpnService 起隧道会新增 vpn 接口，那不是真实网络切换，若计入 key
/// 会自拆刚建好的隧道造成无限重连。去抖 1.5s 后调 onReconnect。
class NetworkWatcher {
  NetworkWatcher({required this.onReconnect});
  final FutureOr<void> Function() onReconnect;

  StreamSubscription<List<ConnectivityResult>>? _sub;
  String _lastKey = '';
  Timer? _timer;

  void start() {
    _sub = Connectivity().onConnectivityChanged.listen((results) {
      final real = results.where((r) => r != ConnectivityResult.vpn).map((r) => r.name).toList()..sort();
      final key = real.join(',');
      if (_lastKey.isEmpty) {
        _lastKey = key; // 首次事件 = 当前态快照，不触发重连
        return;
      }
      if (key == _lastKey) return;
      _lastKey = key;
      debugPrint('[TUNNEL] network changed -> $key, schedule reconnect');
      _timer?.cancel();
      _timer = Timer(const Duration(milliseconds: 1500), onReconnect);
    });
  }

  void dispose() {
    _timer?.cancel();
    _sub?.cancel();
  }
}
