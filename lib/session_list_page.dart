import 'dart:async';

import 'package:flutter/material.dart';

import 'agent_api.dart';
import 'agent_status.dart';
import 'conn_diag.dart';
import 'device_bubbles.dart';
import 'list_api.dart';
import 'main.dart';
import 'theme_colors.dart';

/// 底部「会话」栏目：当前激活项目下最近的 agent + group 会话混排（对齐 PC 端 sessions 页签）。
/// 点 agent 会话 → 进员工聊天；点 group 会话 → 进群聊天。
class SessionListPage extends StatefulWidget {
  const SessionListPage({super.key, this.host, this.onOpenAgent, this.onOpenGroup});
  final DevicePageState? Function()? host;
  final void Function(AgentInfo a)? onOpenAgent;
  final void Function(GroupInfo g)? onOpenGroup;

  @override
  State<SessionListPage> createState() => SessionListPageState();
}

class SessionListPageState extends State<SessionListPage> {
  List<RecentSession> _sessions = const [];
  List<AgentInfo> _agents = const [];
  bool _loading = true;
  String _err = '';
  String _host = '';
  int _port = 31003;

  @override
  void initState() {
    super.initState();
    _load();
    // 状态实时刷新：定时轮询（IndexedStack 下本页常驻，轮询保持运行/空闲徽标新鲜）。
    _timer = Timer.periodic(const Duration(seconds: 5), (_) { if (!_loading) _load(); });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Timer? _timer;
  bool _busy = false;

  Future<void> refresh() => _load();

  Future<void> _load() async {
    if (_busy) return;
    _busy = true;
    try {
      await _doLoad();
    } finally {
      _busy = false;
    }
  }

  Future<void> _doLoad() async {
    final api = await resolveListApi(widget.host);
    if (api == null || !api.configured) {
      if (mounted) setState(() { _loading = false; _err = '尚未配网，请先绑定设备'; });
      return;
    }
    _host = api.host;
    _port = api.port;
    try {
      final results = await Future.wait([api.listAgents(), api.listRecentSessions(limit: 50), api.listGroups()]);
      final agents = results[0] as List<AgentInfo>;
      final groups = results[2] as List<GroupInfo>;
      _groupById = {for (final g in groups) g.id: g};
      // 按载体去重：agent 按 agentId、group 按 groupId，只留最近一条（已 updated_at 倒序，留首个）。
      final seen = <String>{};
      final sessions = <RecentSession>[];
      for (final s in results[1] as List<RecentSession>) {
        final k = s.isGroup ? 'g:${s.groupId}' : 'a:${s.agentId}';
        if (s.isGroup ? s.groupId != 0 : s.agentId.isNotEmpty) {
          if (seen.add(k)) sessions.add(s);
        }
      }
      if (mounted) setState(() { _agents = agents; _sessions = sessions; _loading = false; _err = ''; });
    } catch (e) {
      if (mounted) setState(() { _loading = false; _err = '会话列表获取失败：$e'; });
    }
  }

  AgentInfo? _findAgent(String id) {
    for (final a in _agents) { if (a.id == id) return a; }
    return null;
  }

  Map<String, GroupInfo> _groupById = const {};
  // 群名：优先 listGroups 权威群名，取不到回落会话 title。
  String _groupName(RecentSession s) {
    final g = _groupById[s.groupId.toString()];
    final n = g?.name.trim() ?? '';
    if (n.isNotEmpty) return n;
    return s.title.trim().isEmpty ? '群聊' : s.title.trim();
  }

  @override
  Widget build(BuildContext context) {
    final pal = ThemePalette.of(context);
    return Scaffold(
      appBar: AppBar(
        backgroundColor: Theme.of(context).colorScheme.surface,
        foregroundColor: Theme.of(context).colorScheme.onSurface,
        elevation: 0,
        title: const Text('会话', style: TextStyle(fontWeight: FontWeight.w600)),
        actions: [
          IconButton(onPressed: _load, icon: const Icon(Icons.refresh), tooltip: '刷新'),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator(color: kSeed))
          : _err.isNotEmpty
              ? Center(child: Text(_err, style: TextStyle(color: Colors.grey.shade500)))
              : _sessions.isEmpty
                  ? Center(child: Text('暂无会话', style: TextStyle(color: Colors.grey.shade500)))
                  : RefreshIndicator(
                      color: kSeed,
                      onRefresh: _load,
                      child: ListView.builder(
                        itemExtent: 64,
                        itemCount: _sessions.length,
                        itemBuilder: (_, i) {
                          final s = _sessions[i];
                          if (s.isGroup) {
                            final name = _groupName(s);
                            final g = GroupInfo(id: s.groupId.toString(), name: name);
                            return Container(
                              decoration: BoxDecoration(border: Border(bottom: BorderSide(color: pal.divider))),
                              child: ListTile(
                                dense: true,
                                visualDensity: const VisualDensity(vertical: -1),
                                leading: _groupAvatar(g),
                                title: Text(name, style: TextStyle(color: pal.text)),
                                trailing: _statusBadge(s.status),
                                onTap: () => widget.onOpenGroup?.call(g),
                              ),
                            );
                          }
                          final a = _findAgent(s.agentId);
                          if (a == null) return const SizedBox.shrink();
                          return Container(
                            decoration: BoxDecoration(border: Border(bottom: BorderSide(color: pal.divider))),
                            child: ListTile(
                              dense: true,
                              visualDensity: const VisualDensity(vertical: -1),
                              leading: buildAgentAvatar(a, 40, kSeed, resolveAvatarUrl(a.avatar, _host, _port)),
                              title: Text(a.name.isEmpty ? a.id : a.name, style: TextStyle(color: pal.text)),
                              subtitle: a.roleName.isNotEmpty
                                  ? Text(a.roleName, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12, color: Colors.grey.shade500))
                                  : null,
                              trailing: _statusBadge(a.status),
                              onTap: () => widget.onOpenAgent?.call(a),
                            ),
                          );
                        },
                      ),
                    ),
    );
  }

  // 运行状态徽标（与员工列表同口径）。
  Widget _statusBadge(String status) {
    final b = agentRunBadge(status);
    if (b == null) return const SizedBox.shrink();
    final running = status.trim().toLowerCase() == 'running';
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(width: 8, height: 8, decoration: BoxDecoration(color: b.$2, shape: BoxShape.circle)),
        const SizedBox(width: 5),
        Text(b.$1, style: TextStyle(fontSize: 12, color: running ? b.$2 : Colors.grey.shade500)),
      ],
    );
  }

  Widget _groupAvatar(GroupInfo g) {
    final ch = g.name.isNotEmpty ? g.name.characters.first : '群';
    return Container(
      width: 40, height: 40,
      decoration: BoxDecoration(color: kSeed.withValues(alpha: 0.15), shape: BoxShape.circle),
      alignment: Alignment.center,
      child: Text(ch, style: TextStyle(fontSize: 16.8, fontWeight: FontWeight.w700, color: kSeed)),
    );
  }
}
