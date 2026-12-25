import 'package:flutter/material.dart';

import 'agent_api.dart';
import 'conn_diag.dart';
import 'list_api.dart';
import 'main.dart';
import 'theme_colors.dart';
import 'top_toast.dart';

/// 首页「项目」标签：项目列表（名称 + 描述 + 状态徽标）。点项目切换当前项目。
/// 凭证从 SharedPreferences 读（与配网下发同源）。
class ProjectListPage extends StatefulWidget {
  const ProjectListPage({super.key, this.host, this.onProjectSwitched});
  // 提供常驻聊天页 state（连接层），切换项目后刷新其会话。null = 未就绪。
  final DevicePageState? Function()? host;
  // 切换项目后额外回调（刷新群列表等）。
  final VoidCallback? onProjectSwitched;

  @override
  State<ProjectListPage> createState() => ProjectListPageState();
}

class ProjectListPageState extends State<ProjectListPage> {
  List<ProjectInfo> _projects = const [];
  bool _loading = true;
  String _err = '';
  int _currentId = 0; // 本地记住已切换的项目（高亮）。
  // 「全部项目」开关（真源=后端 system_meta，与 PC 同源）。
  bool _showAll = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<AgentApi?> _mkApi() async => resolveListApi(widget.host);

  Future<void> refresh() => _load();

  Future<void> _load() async {
    final api = await _mkApi();
    if (api == null) {
      if (mounted) setState(() { _loading = false; _err = '尚未配网，请先绑定设备'; });
      return;
    }
    try {
      final list = await api.listProjects();
      // 按激活时间(activatedAt)逆序排（datetime 串字典序=时间序）；未激活（空）排最后。
      list.sort((a, b) => b.activatedAt.compareTo(a.activatedAt));
      debugPrint('[PROJ] sorted by activatedAt: ${list.map((p) => "${p.name}=${p.activatedAt} act=${p.hasActive}").join(", ")}');
      try { _showAll = await api.showAllProjects(); } catch (_) {}
      if (mounted) setState(() { _projects = list; _loading = false; _err = ''; });
    } catch (e) {
      if (mounted) setState(() { _loading = false; _err = '项目列表获取失败：$e'; });
    }
  }

  Future<void> _switch(ProjectInfo p) async {
    final api = await _mkApi();
    if (api == null) return;
    try {
      await api.switchProject(p.id);
      // 切换成功后刷新聊天页会话（员工会话跟着切到新项目）。
      await widget.host?.call()?.refreshSession();
      widget.onProjectSwitched?.call();
      // 切换后直接关闭项目页（不留在项目页）；提示走底部 SnackBar（不挡顶部）。
      if (mounted) {
        Navigator.of(context).pop();
      }
      rootScaffoldMessengerKey.currentState
        ?..clearSnackBars()
        ..showSnackBar(SnackBar(content: Text('已切换到「${p.name}」')));
    } catch (e) {
      rootScaffoldMessengerKey.currentState
        ?..clearSnackBars()
        ..showSnackBar(SnackBar(content: Text('切换失败：$e')));
    }
  }

  Widget _avatar(ProjectInfo p) {
    final ch = p.name.isNotEmpty ? p.name.characters.first : '项';
    return Container(
      width: 40,
      height: 40,
      decoration: BoxDecoration(color: kSeed.withValues(alpha: 0.15), borderRadius: BorderRadius.circular(8)),
      alignment: Alignment.center,
      child: Text(ch, style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700, color: kSeed)),
    );
  }

  // 当前激活项目徽标（与会话列表运行徽标同口径）。
  Widget _activeBadge(bool active) {
    if (!active) return const SizedBox.shrink();
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(width: 8, height: 8, decoration: BoxDecoration(color: kSeed, shape: BoxShape.circle)),
        const SizedBox(width: 5),
        Text('当前', style: TextStyle(fontSize: 12, color: kSeed)),
      ],
    );
  }

  // 工作中徽标：该项目下有会话正在跑（hasActive）。与「当前」不同维度，可并存。
  Widget _workingBadge(bool working) {
    if (!working) return const SizedBox.shrink();
    const c = Color(0xFFE8890C);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(width: 8, height: 8, decoration: const BoxDecoration(color: c, shape: BoxShape.circle)),
        const SizedBox(width: 4),
        Text('工作中', style: const TextStyle(fontSize: 12, color: c)),
      ],
    );
  }

  @override
  // created_at = SQLite datetime('now') UTC 串（YYYY-MM-DD HH:MM:SS），取日期部分作副标题。
  String _createdText(String raw) {
    final s = raw.trim();
    if (s.isEmpty) return '创建时间未知';
    final date = s.split(' ').first;
    return '创建于 $date';
  }

  // 顶部「全部项目」开关：读写后端 system_meta 真源（与 PC 同源），切换后刷新会话列表。
  Widget _allProjectsTile(ThemePalette pal) {
    return Container(
      decoration: BoxDecoration(border: Border(bottom: BorderSide(color: pal.divider))),
      child: ListTile(
        dense: true,
        visualDensity: const VisualDensity(vertical: -1),
        leading: const Icon(Icons.apps_outlined, color: kSeed),
        title: Text('全部项目', style: TextStyle(color: pal.text)),
        subtitle: Text('开启后会话列表显示所有项目的会话', maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12, color: Colors.grey.shade500)),
        onTap: () => _toggleShowAll(!_showAll),
        trailing: Transform.scale(
          scale: 0.8,
          child: Switch(
            value: _showAll,
            activeColor: kSeed,
            onChanged: (on) {
              debugPrint('[SHOWALL] onChanged on=$on');
              _toggleShowAll(on);
            },
          ),
        ),
      ),
    );
  }

  // 切换「全部项目」：写后端 system_meta 真源（与 PC 同源）后刷新会话列表。
  Future<void> _toggleShowAll(bool on) async {
    debugPrint('[SHOWALL] toggle -> $on');
    setState(() => _showAll = on);
    final api = await _mkApi();
    if (api == null) { debugPrint('[SHOWALL] api null'); return; }
    try {
      await api.setShowAllProjects(on);
      debugPrint('[SHOWALL] set ok on=$on');
    } catch (e) {
      debugPrint('[SHOWALL] set fail $e');
    }
    widget.onProjectSwitched?.call();
  }

  // 在线/离线 Switch 开关：开=在线，关=离线。切换调 presence 端点（不触发切项目）。
  Widget _presenceSwitch(ProjectInfo p) {
    final offline = p.presence.trim().toLowerCase() == 'offline';
    return Transform.scale(
      scale: 0.7,
      child: Switch(
        value: !offline,
        activeColor: kSeed,
        onChanged: (_) => _togglePresence(p),
      ),
    );
  }

  Future<void> _togglePresence(ProjectInfo p) async {
    final api = await _mkApi();
    if (api == null) return;
    final next = p.presence.trim().toLowerCase() == 'offline' ? 'online' : 'offline';
    try {
      await api.setProjectPresence(p.id, next);
      await _load();
      if (mounted) showTopToast(context, '「${p.name}」已设为${next == 'offline' ? '离线' : '在线'}');
    } catch (e) {
      if (mounted) showTopToast(context, '设置失败：$e');
    }
  }

  Widget build(BuildContext context) {
    final pal = ThemePalette.of(context);
    return Scaffold(
      appBar: AppBar(
        backgroundColor: Theme.of(context).colorScheme.surface,
        foregroundColor: Theme.of(context).colorScheme.onSurface,
        elevation: 0,
        title: const Text('项目', style: TextStyle(fontWeight: FontWeight.w600)),
        actions: [
          IconButton(onPressed: _load, icon: const Icon(Icons.refresh), tooltip: '刷新'),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator(color: kSeed))
          : _err.isNotEmpty
              ? Center(child: Text(_err, style: TextStyle(color: Colors.grey.shade500)))
              : _projects.isEmpty
                  ? Center(child: Text('暂无项目', style: TextStyle(color: Colors.grey.shade500)))
                  : RefreshIndicator(
                      color: kSeed,
                      onRefresh: _load,
                      child: ListView.builder(
                        itemCount: _projects.length + 1,
                        itemBuilder: (_, i) {
                          if (i == 0) return _allProjectsTile(pal);
                          final p = _projects[i - 1];
                          final cur = p.status.trim().toLowerCase() == 'active';
                          return Container(
                            decoration: BoxDecoration(border: Border(bottom: BorderSide(color: pal.divider))),
                            child: ListTile(
                              dense: true,
                              visualDensity: const VisualDensity(vertical: -1),
                              leading: _avatar(p),
                              title: Text(p.name, style: TextStyle(color: pal.text)),
                              subtitle: Text(_createdText(p.createdAt), maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12, color: Colors.grey.shade500)),
                              trailing: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  // 激活项目必然在线，不显在线/离线开关。
                                  if (!cur) _presenceSwitch(p),
                                  _workingBadge(p.hasActive),
                                  if (p.hasActive) const SizedBox(width: 10),
                                  _activeBadge(cur),
                                ],
                              ),
                              onTap: () => _switch(p),
                            ),
                          );
                        },
                      ),
                    ),
    );
  }
}
