import 'package:flutter/material.dart';

import 'agent_api.dart';
import 'conn_diag.dart';
import 'list_api.dart';
import 'main.dart';
import 'theme_colors.dart';

/// 首页「项目」标签：项目列表（名称 + 描述 + 状态徽标）。点项目切换当前项目。
/// 凭证从 SharedPreferences 读（与配网下发同源）。
class ProjectListPage extends StatefulWidget {
  const ProjectListPage({super.key, this.host, this.onProjectSwitched});
  // 提供常驻聊天页 state（连接层），切换项目后刷新其会话。null = 未就绪。
  final DevicePageState? Function()? host;
  // 切换项目后额外回调（刷新群列表等）。
  final VoidCallback? onProjectSwitched;

  @override
  State<ProjectListPage> createState() => _ProjectListPageState();
}

class _ProjectListPageState extends State<ProjectListPage> {
  List<ProjectInfo> _projects = const [];
  bool _loading = true;
  String _err = '';
  int _currentId = 0; // 本地记住已切换的项目（高亮）。

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<AgentApi?> _mkApi() async => resolveListApi(widget.host);

  Future<void> _load() async {
    final api = await _mkApi();
    if (api == null) {
      if (mounted) setState(() { _loading = false; _err = '尚未配网，请先绑定设备'; });
      return;
    }
    try {
      final list = await api.listProjects();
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
      // 重拉项目列表：拿后端最新 status，旧激活项会变非 active（避免两项同时打勾）。
      await _load();
      if (mounted) {
        setState(() => _currentId = p.id);
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('已切换到「${p.name}」')));
      }
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('切换失败：$e')));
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

  @override
  // created_at = SQLite datetime('now') UTC 串（YYYY-MM-DD HH:MM:SS），取日期部分作副标题。
  String _createdText(String raw) {
    final s = raw.trim();
    if (s.isEmpty) return '创建时间未知';
    final date = s.split(' ').first;
    return '创建于 $date';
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
                        itemExtent: 64,
                        itemCount: _projects.length,
                        itemBuilder: (_, i) {
                          final p = _projects[i];
                          final cur = p.status.trim().toLowerCase() == 'active';
                          return Container(
                            decoration: BoxDecoration(border: Border(bottom: BorderSide(color: pal.divider))),
                            child: ListTile(
                              dense: true,
                              visualDensity: const VisualDensity(vertical: -1),
                              leading: _avatar(p),
                              title: Text(p.name, style: TextStyle(color: pal.text)),
                              subtitle: Text(_createdText(p.createdAt), maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12, color: Colors.grey.shade500)),
                              trailing: _activeBadge(cur),
                              onTap: () => _switch(p),
                            ),
                          );
                        },
                      ),
                    ),
    );
  }
}
