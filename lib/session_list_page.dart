import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_slidable/flutter_slidable.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'agent_api.dart';
import 'agent_status.dart';
import 'conn_diag.dart';
import 'device_bubbles.dart';
import 'list_api.dart';
import 'main.dart';
import 'toast_center.dart';
import 'gateway_profiles.dart';
import 'theme_colors.dart';

/// 底部「会话」栏目：当前激活项目下最近的 agent + group 会话混排（对齐 PC 端 sessions 页签）。
/// 点 agent 会话 → 进员工聊天；点 group 会话 → 进群聊天。
class SessionListPage extends StatefulWidget {
  const SessionListPage({super.key, this.host, this.onOpenAgent, this.onOpenGroup, this.onOpenSession, this.onOpenProjects});
  final DevicePageState? Function()? host;
  final void Function(AgentInfo a)? onOpenAgent;
  final void Function(GroupInfo g)? onOpenGroup;
  // 定时/任务会话：点开只读历史页（不可设为主会话）。
  final void Function(RecentSession s)? onOpenSession;
  // 点顶部项目名 → 弹出切换项目页。
  final VoidCallback? onOpenProjects;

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
  // 会话搜索：按员工名称/职位（群按群名）过滤。
  bool _searching = false;
  final TextEditingController _q = TextEditingController();
  // 全部项目模式：开=列出所有项目会话（core all=1），每行显所属项目名。持久化 sp。
  bool _allProjects = false;
  // 当前激活项目名（标题区显示，告诉用户当前看的是哪个项目）。
  String _currentProject = '';
  // 当前生效网关名（标题区项目名后面显示，点选切换）。
  String _currentGateway = '';
  // 当前生效网关 key（顶部网关标签高亮用）。
  String _curGatewayKey = '';
  // 全部已保存网关档案（顶部标签直接点选切换）。
  List<GatewayProfile> _gatewayList = const [];

  @override
  void initState() {
    super.initState();
    _loadReadAt();
    _load();
  }

  @override
  void dispose() {
    _q.dispose();
    super.dispose();
  }

  bool _busy = false;

  Future<void> refresh() => _load();

  // 加载全部网关档案 + 当前生效 key（与设置页 curKey 同口径：优先 host:port）。
  Future<void> _loadGateways() async {
    final sp = await SharedPreferences.getInstance();
    final curHost = sp.getString('host') ?? '';
    final curPort = sp.getString('port') ?? '';
    final cur = curHost.isNotEmpty ? '$curHost:$curPort' : (sp.getString('id') ?? '');
    final list = await GatewayProfiles().load();
    if (!mounted) return;
    setState(() {
      _gatewayList = list;
      _curGatewayKey = cur;
    });
  }

  // 顶部标签直接点选切换网关：同一台不响应；切完重载会话/项目。
  Future<void> _switchGatewayTap(GatewayProfile p) async {
    if (p.key == _curGatewayKey) return;
    final st = widget.host?.call();
    if (st == null) {
      if (mounted) showCenterToast(context, '切换失败：连接层未就绪');
      return;
    }
    await st.switchGateway(p);
    if (!mounted) return;
    showCenterToast(context, '已切到 ${p.label}');
    _load();
  }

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
    final t0 = DateTime.now().millisecondsSinceEpoch;
    final api = await resolveListApi(widget.host);
    debugPrint('[LIST] resolveListApi +${DateTime.now().millisecondsSinceEpoch - t0}ms configured=${api?.configured}');
    if (api == null || !api.configured) {
      if (mounted) setState(() { _loading = false; _err = '尚未配网，请先绑定设备'; });
      return;
    }
    _host = api.host;
    _port = api.port;
    try {
      final t1 = DateTime.now().millisecondsSinceEpoch;
      final agents = await api.listAgents();
      final tA = DateTime.now().millisecondsSinceEpoch;
      // 先读「全部项目」开关真值（后端 system_meta，与 PC 同源），再按它拉会话。
      try { _allProjects = await api.showAllProjects(); } catch (_) {}
      final sessions = await api.listRecentSessions(limit: 50, all: _allProjects);
      final tS = DateTime.now().millisecondsSinceEpoch;
      final groups = await api.listGroups();
      final tG = DateTime.now().millisecondsSinceEpoch;
      // 当前激活项目名（标题区显示）。
      try {
        final pn = await api.currentProjectName();
        if (mounted) _currentProject = pn;
      } catch (_) {}
      // 全部网关档案 + 当前生效 key（顶部标签直接点选切换）。
      try { await _loadGateways(); } catch (_) {}
      debugPrint('[LIST] agents=${tA - t1}ms sessions=${tS - tA}ms groups=${tG - tS}ms total +${tG - t0}ms');
      _groupById = {for (final g in groups) g.id: g};
      // 按载体去重：agent 按 agentId、group 按 groupId，只留最近一条（已 updated_at 倒序，留首个）。
      final seen = <String>{};
      final sessList = <RecentSession>[];
      for (final s in sessions) {
        // 去重：agent 按 agentId、group 按 groupId、task/cron 按 sessionId（它们与员工主会话共享 agentId，不能按 agentId 折叠）。
        final k = _skey(s);
        final valid = s.isGroup ? s.groupId != 0 : (s.isManaged ? s.sessionId.isNotEmpty : s.agentId.isNotEmpty);
        if (valid && seen.add(k)) sessList.add(s);
      }
      if (mounted) setState(() { _agents = agents; _sessions = sessList; _loading = false; _err = ''; });
      // 首次见到的会话（无基线）只存当前 updatedAt 作基线，不标未读（防历史会话全变红点）。
      final firstSeen = sessList.where((s) => !_readAt.containsKey(_skey(s))).toList();
      if (firstSeen.isNotEmpty) {
        final sp = await SharedPreferences.getInstance();
        final m = Map<String, int>.from(_readAt);
        for (final s in firstSeen) {
          m[_skey(s)] = s.updatedAt;
        }
        _readAt = m;
        await sp.setString('session_read_at', jsonEncode(m));
        if (mounted) setState(() {});
      }
    } catch (e) {
      if (mounted) setState(() { _loading = false; _err = '会话列表获取失败：$e'; });
    }
  }

  AgentInfo? _findAgent(String id) {
    for (final a in _agents) { if (a.id == id) return a; }
    return null;
  }

  Map<String, GroupInfo> _groupById = const {};

  // 微信式未读红点：本地存每个会话「上次查看时的 updatedAt」（key=a:agentId / g:groupId）。
  // 未读 = 当前 updatedAt > 存储值（会话有新动静且未点开）。首次见到某会话只存基线不标未读。
  Map<String, int> _readAt = const {};

  String _skey(RecentSession s) => s.isGroup
      ? 'g:${s.groupId}'
      : (s.isManaged || _allProjects
          ? 's:${s.sessionId}' // 全部项目模式：同一员工在不同项目各有 main 会话（sessionId 不同），不能按 agentId 折叠。
          : 'a:${s.agentId}');

  Future<void> _loadReadAt() async {
    final sp = await SharedPreferences.getInstance();
    final raw = sp.getString('session_read_at');
    if (raw == null) return;
    try {
      final m = jsonDecode(raw) as Map<String, dynamic>;
      _readAt = {for (final e in m.entries) e.key: (e.value as num).toInt()};
    } catch (_) {}
  }

  Future<void> _markRead(String key, int updatedAt) async {
    final sp = await SharedPreferences.getInstance();
    final m = Map<String, int>.from(_readAt)..[key] = updatedAt;
    _readAt = m;
    await sp.setString('session_read_at', jsonEncode(m));
    if (mounted) setState(() {});
  }
  // 群名：优先 listGroups 权威群名，取不到回落会话 title。
  String _groupName(RecentSession s) {
    final g = _groupById[s.groupId.toString()];
    final n = g?.name.trim() ?? '';
    if (n.isNotEmpty) return n;
    return s.title.trim().isEmpty ? '群聊' : s.title.trim();
  }

  // 搜索过滤：按查询词过滤会话（agent 按名称/职位，群按群名，大小写不敏感）。
  List<RecentSession> _filtered() {
    final kw = _q.text.trim().toLowerCase();
    if (kw.isEmpty) return _sessions;
    return _sessions.where((s) {
      if (s.isGroup) {
        return _groupName(s).toLowerCase().contains(kw);
      }
      final a = _findAgent(s.agentId);
      if (a == null) return false;
      return a.name.toLowerCase().contains(kw) || a.roleName.toLowerCase().contains(kw);
    }).toList();
  }

  @override
  Widget build(BuildContext context) {
    final pal = ThemePalette.of(context);
    return Scaffold(
      appBar: AppBar(
        backgroundColor: Theme.of(context).colorScheme.surface,
        foregroundColor: Theme.of(context).colorScheme.onSurface,
        elevation: 0,
        title: _searching
            ? TextField(
                controller: _q,
                autofocus: true,
                decoration: const InputDecoration(
                  hintText: '搜索员工名称/职位',
                  border: InputBorder.none,
                ),
                onChanged: (_) => setState(() {}),
              )
            : Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(_allProjects ? '全部会话' : '会话', style: const TextStyle(fontWeight: FontWeight.w600)),
                  if (_currentProject.isNotEmpty) ...[
                    const SizedBox(width: 6),
                    Flexible(
                      child: InkWell(
                        onTap: widget.onOpenProjects,
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Flexible(
                              child: Text(
                                '· $_currentProject',
                                style: TextStyle(fontWeight: FontWeight.w500, fontSize: 13, color: Colors.grey.shade500),
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                            const Icon(Icons.expand_more, size: 16, color: Colors.grey),
                          ],
                        ),
                      ),
                    ),
                  ],
                  const SizedBox(width: 8),
                  // 网关：多台时直接点选切换（来回点），当前高亮；单台只显示名字不可点。
                  Flexible(
                    child: _gatewayList.length <= 1
                        ? Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Flexible(
                                child: Text(
                                  '· ${_gatewayList.isEmpty ? '网关' : _gatewayList.first.label}',
                                  style: TextStyle(fontWeight: FontWeight.w500, fontSize: 13, color: Colors.grey.shade500),
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                            ],
                          )
                        : SingleChildScrollView(
                            scrollDirection: Axis.horizontal,
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                const Icon(Icons.hub_outlined, size: 15, color: Colors.grey),
                                const SizedBox(width: 4),
                                for (final p in _gatewayList)
                                  Padding(
                                    padding: const EdgeInsets.only(right: 6),
                                    child: InkWell(
                                      onTap: () => _switchGatewayTap(p),
                                      child: Container(
                                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                                        decoration: BoxDecoration(
                                          color: p.key == _curGatewayKey ? kSeed.withValues(alpha: 0.18) : Colors.transparent,
                                          borderRadius: BorderRadius.circular(6),
                                          border: Border.all(color: p.key == _curGatewayKey ? kSeed : Colors.grey.shade400),
                                        ),
                                        child: Text(
                                          p.label,
                                          style: TextStyle(
                                            fontSize: 12,
                                            fontWeight: p.key == _curGatewayKey ? FontWeight.w600 : FontWeight.w500,
                                            color: p.key == _curGatewayKey ? kSeed : Colors.grey.shade500,
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                              ],
                            ),
                          ),
                  ),
                ],
              ),
        actions: [
          IconButton(
            onPressed: () => setState(() {
              _searching = !_searching;
              if (!_searching) _q.clear();
            }),
            icon: Icon(_searching ? Icons.close : Icons.search),
            tooltip: _searching ? '关闭搜索' : '搜索',
          ),
          IconButton(onPressed: _load, icon: const Icon(Icons.refresh), tooltip: '刷新'),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator(color: kSeed))
          : _err.isNotEmpty
              ? Center(child: Text(_err, style: TextStyle(color: Colors.grey.shade500)))
              : _sessions.isEmpty
                  ? Center(child: Text('暂无会话', style: TextStyle(color: Colors.grey.shade500)))
                  : Builder(builder: (context) {
                      final list = _filtered();
                      if (list.isEmpty) {
                        return Center(child: Text('无匹配会话', style: TextStyle(color: Colors.grey.shade500)));
                      }
                      return RefreshIndicator(
                        color: kSeed,
                        onRefresh: _load,
                        child: ListView.builder(
                          itemExtent: 64,
                          itemCount: list.length,
                          itemBuilder: (_, i) {
                            final s = list[i];
                          if (s.isGroup) {
                            final name = _groupName(s);
                            final g = GroupInfo(id: s.groupId.toString(), name: name);
                            final key = _skey(s);
                            return _row(
                              pal,
                              avatar: buildAgentAvatar(AgentInfo(id: g.id, name: g.name, avatar: g.avatar), 40, kSeed, resolveAvatarUrl(g.avatar, _host, _port)),
                              title: name,
                              subtitle: '群聊',
                              project: _allProjects ? s.projectName : '',
                              status: s.status,
                              unread: s.updatedAt > (_readAt[key] ?? s.updatedAt),
                              onTap: () { _markRead(key, s.updatedAt); widget.onOpenGroup?.call(g); },
                            );
                          }
                          final a = _findAgent(s.agentId);
                          if (a == null) return const SizedBox.shrink();
                          final key = _skey(s);
                          if (s.isManaged) {
                            // 定时/任务/心跳会话：徽标=类型，标题=员工名（避免与类型重复），点开只读历史页。
                            final label = s.isCron ? '定时' : (s.isHeartbeat ? '心跳' : '任务');
                            return _row(
                              pal,
                              avatar: buildAgentAvatar(a, 40, kSeed, resolveAvatarUrl(a.avatar, _host, _port)),
                              title: a.name.isEmpty ? a.id : a.name,
                              subtitle: a.roleName,
                              kind: label,
                              project: _allProjects ? s.projectName : '',
                              status: s.status,
                              unread: s.updatedAt > (_readAt[key] ?? s.updatedAt),
                              onTap: () { _markRead(key, s.updatedAt); widget.onOpenSession?.call(s); },
                            );
                          }
                          // 当前绑定会话（一直在聊、消息都看到）不显红点，不依赖聊天页是否可见。
                          final boundId = widget.host?.call()?.boundAgentId ?? '';
                          final isActive = boundId.isNotEmpty && s.agentId == boundId;
                          return _row(
                            pal,
                            avatar: buildAgentAvatar(a, 40, kSeed, resolveAvatarUrl(a.avatar, _host, _port)),
                            title: a.name.isEmpty ? a.id : a.name,
                            subtitle: a.roleName,
                            project: _allProjects ? s.projectName : '',
                            status: s.status.isNotEmpty ? s.status : a.status,
                            unread: !isActive && s.updatedAt > (_readAt[key] ?? s.updatedAt),
                            onTap: () { _markRead(key, s.updatedAt); widget.onOpenSession?.call(s); },
                            onDelete: () => _deleteSession(s),
                          );
                        },
                      ),
                      );
                    }),
    );
  }

  // 会话行（群/单聊共用一套）：头像 + 标题 + 副标题 + 状态徽标。群补副标题保证与单聊行垂直对齐一致。
  // project 非空（全部项目模式）：标题后加项目名徽标区分会话来源。
  // onDelete 非空（非群会话）：左滑露出删除按钮，点击删该会话。
  Widget _row(ThemePalette pal, {required Widget avatar, required String title, required String subtitle, String kind = '', String project = '', required String status, required bool unread, required VoidCallback onTap, VoidCallback? onDelete}) {
    final tile = Container(
      decoration: BoxDecoration(border: Border(bottom: BorderSide(color: pal.divider))),
      child: ListTile(
        dense: true,
        visualDensity: const VisualDensity(vertical: -1),
        leading: unread
            ? Stack(
                clipBehavior: Clip.none,
                children: [
                  avatar,
                  Positioned(
                    right: -2,
                    top: -2,
                    child: Container(width: 10, height: 10, decoration: BoxDecoration(color: const Color(0xFFE53935), shape: BoxShape.circle, border: Border.all(color: pal.surface, width: 1.5))),
                  ),
                ],
              )
            : avatar,
        title: Row(
          children: [
            Flexible(child: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: pal.text))),
            if (kind.isNotEmpty)
              Container(
                margin: const EdgeInsets.only(left: 6),
                padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                decoration: BoxDecoration(color: pal.chipBg, borderRadius: BorderRadius.circular(4)),
                child: Text(kind, style: TextStyle(fontSize: 11, color: pal.text)),
              ),
            if (project.isNotEmpty)
              Flexible(
                child: Container(
                  margin: const EdgeInsets.only(left: 6),
                  padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                  decoration: BoxDecoration(color: kSeed.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(4)),
                  child: Text(project, maxLines: 1, overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 11, color: kSeed)),
                ),
              ),
          ],
        ),
        subtitle: subtitle.isNotEmpty
            ? Text(subtitle, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12, color: Colors.grey.shade500))
            : null,
        trailing: _statusBadge(status),
        onTap: onTap,
      ),
    );
    if (onDelete == null) return tile;
    return Slidable(
      key: ValueKey(title + subtitle + status),
      endActionPane: ActionPane(
        motion: const ScrollMotion(),
        children: [
          SlidableAction(
            backgroundColor: const Color(0xFFE53935),
            foregroundColor: Colors.white,
            icon: Icons.delete_outline,
            label: '删除',
            onPressed: (_) => onDelete(),
          ),
        ],
      ),
      child: tile,
    );
  }

  // 左滑删除会话：调后端删除端点，成功后刷新列表。
  Future<void> _deleteSession(RecentSession s) async {
    final api = await resolveListApi(widget.host);
    if (api == null || !api.configured) {
      if (mounted) showCenterToast(context, '未配置网关，无法删除');
      return;
    }
    try {
      await api.deleteSession(s.sessionId);
      if (mounted) {
        showCenterToast(context, '已删除');
        _load();
      }
    } catch (e) {
      if (mounted) showCenterToast(context, '删除失败: $e');
    }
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
}
