import 'package:flutter/material.dart';

import 'agent_api.dart';
import 'app_web_page.dart';
import 'conn_diag.dart';
import 'list_api.dart';
import 'main.dart';
import 'theme_colors.dart';
import 'top_toast.dart';

/// 首页「应用」标签：PC 端接入的应用列表（emoji/名称/描述/运行态）。点应用打开其界面（WebView）。
/// 凭证从 SharedPreferences 读（与配网下发同源）。
class AppListPage extends StatefulWidget {
  const AppListPage({super.key, this.host});
  final DevicePageState? Function()? host;

  @override
  State<AppListPage> createState() => AppListPageState();
}

class AppListPageState extends State<AppListPage> {
  List<AppInfo> _apps = const [];
  bool _loading = true;
  String _err = '';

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
      final list = await api.listApps();
      if (mounted) setState(() { _apps = list; _loading = false; _err = ''; });
    } catch (e) {
      if (mounted) setState(() { _loading = false; _err = '应用列表获取失败：$e'; });
    }
  }

  Future<void> _toggleRun(AppInfo a) async {
    final api = await _mkApi();
    if (api == null) return;
    try {
      if (a.isRunning) {
        await api.stopApp(a.id);
        if (mounted) showTopToast(context, '已停止「${a.name}」');
      } else {
        await api.startApp(a.id);
        if (mounted) showTopToast(context, '已启动「${a.name}」');
      }
      await _load(); // 重拉列表刷新运行态
    } catch (e) {
      if (mounted) showTopToast(context, '操作失败：$e');
    }
  }

  Future<void> _open(AppInfo a) async {
    final api = await _mkApi();
    if (api == null) return;
    if (!a.hasUi) {
      if (mounted) showTopToast(context, '「${a.name}」无界面');
      return;
    }
    final port = a.effectivePort;
    if (port == 0) {
      if (mounted) showTopToast(context, '「${a.name}」未运行，无端口');
      return;
    }
    // 局域网：直连应用端口 http://<host>:<appPort>/。
    // 外网（隧道）：只连网关端口，网关按 /app/{id}/ 前缀反代到本机应用端口。
    final tunnel = widget.host?.call()?.tunnelMode ?? false;
    final url = tunnel
        ? 'http://${api.host}:${api.port}/app/${a.id}/'
        : 'http://${api.host}:$port/';
    if (!mounted) return;
    await Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => AppWebPage(title: a.name, url: url),
    ));
  }

  Widget _avatar(AppInfo a) {
    final label = a.emoji.isNotEmpty ? a.emoji : (a.name.isNotEmpty ? a.name.characters.first : '应');
    return Container(
      width: 40,
      height: 40,
      decoration: BoxDecoration(color: kSeed.withValues(alpha: 0.15), borderRadius: BorderRadius.circular(8)),
      alignment: Alignment.center,
      child: Text(label, style: TextStyle(fontSize: a.emoji.isNotEmpty ? 20 : 17, fontWeight: FontWeight.w700, color: kSeed)),
    );
  }

  Widget _runBadge(AppInfo a) {
    final color = a.isRunning ? kSeed : Colors.grey.shade400;
    final label = a.isRunning ? '运行中' : '已停止';
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(width: 8, height: 8, decoration: BoxDecoration(color: color, shape: BoxShape.circle)),
        const SizedBox(width: 5),
        Text(label, style: TextStyle(fontSize: 12, color: Colors.grey.shade500)),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final pal = ThemePalette.of(context);
    return Scaffold(
      appBar: AppBar(
        backgroundColor: Theme.of(context).colorScheme.surface,
        foregroundColor: Theme.of(context).colorScheme.onSurface,
        elevation: 0,
        title: const Text('应用', style: TextStyle(fontWeight: FontWeight.w600)),
        actions: [
          IconButton(onPressed: _load, icon: const Icon(Icons.refresh), tooltip: '刷新'),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator(color: kSeed))
          : _err.isNotEmpty
              ? Center(child: Text(_err, style: TextStyle(color: Colors.grey.shade500)))
              : _apps.isEmpty
                  ? Center(child: Text('暂无应用', style: TextStyle(color: Colors.grey.shade500)))
                  : RefreshIndicator(
                      color: kSeed,
                      onRefresh: _load,
                      child: ListView.builder(
                        itemExtent: 64,
                        itemCount: _apps.length,
                        itemBuilder: (_, i) {
                          final a = _apps[i];
                          return Container(
                            decoration: BoxDecoration(border: Border(bottom: BorderSide(color: pal.divider))),
                            child: Dismissible(
                              key: ValueKey('app_${a.id}'),
                              direction: DismissDirection.endToStart,
                              background: const ColoredBox(color: Colors.transparent),
                              secondaryBackground: Container(
                                color: a.isRunning ? Colors.red.shade400 : kSeed.withValues(alpha: 0.75),
                                alignment: Alignment.centerRight,
                                padding: const EdgeInsets.only(right: 16),
                                child: Text(a.isRunning ? '停止' : '启动',
                                    style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w600)),
                              ),
                              confirmDismiss: (_) async {
                                await _toggleRun(a);
                                return false; // 不删除，仅触发启停
                              },
                              child: ListTile(
                                dense: true,
                                visualDensity: const VisualDensity(vertical: -1),
                                leading: _avatar(a),
                                title: Text(a.name, style: TextStyle(color: pal.text)),
                                subtitle: Text(a.description, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12, color: Colors.grey.shade500)),
                                trailing: _runBadge(a),
                                onTap: () => _open(a),
                              ),
                            ),
                          );
                        },
                      ),
                    ),
    );
  }
}
