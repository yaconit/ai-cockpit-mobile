import 'package:flutter/material.dart';

import 'agent_api.dart';
import 'conn_diag.dart';
import 'list_api.dart';
import 'main.dart';
import 'task_detail_page.dart';
import 'theme_colors.dart';

/// 首页「任务」标签：当前激活项目下正在执行的任务列表。点任务看执行步骤与状态。
/// 凭证从连接层（聊天页）取（与配网下发同源）。
class TaskListPage extends StatefulWidget {
  const TaskListPage({super.key, this.host});
  // 提供常驻聊天页 state（连接层）。null = 尚未就绪。
  final DevicePageState? Function()? host;

  @override
  State<TaskListPage> createState() => TaskListPageState();
}

class TaskListPageState extends State<TaskListPage> {
  List<TaskInfo> _tasks = const [];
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
      final list = await api.listTasks();
      // 按创建时间逆序（createdAt = SQLite datetime UTC 串，字典序即时间序；空串排末）。
      list.sort((a, b) {
        final ca = a.createdAt.trim(), cb = b.createdAt.trim();
        if (ca.isEmpty && cb.isEmpty) return b.id.compareTo(a.id);
        if (ca.isEmpty) return 1;
        if (cb.isEmpty) return -1;
        return cb.compareTo(ca);
      });
      if (mounted) setState(() { _tasks = list; _loading = false; _err = ''; });
    } catch (e) {
      if (mounted) setState(() { _loading = false; _err = '任务列表获取失败：$e'; });
    }
  }

  // 任务状态徽标（全中文）：in-progress→进行中(绿) / completed→已完成(灰) / failed→异常(红) / paused→已暂停(橙)。
  Widget _statusBadge(String status) {
    final s = status.trim().toLowerCase();
    Color c;
    String label;
    switch (s) {
      case 'in-progress':
      case 'running':
      case 'active':
        c = kSeed; label = '进行中'; break;
      case 'completed':
      case 'done':
      case 'archived':
        c = Colors.grey; label = '已完成'; break;
      case 'failed':
      case 'error':
        c = Colors.redAccent; label = '异常'; break;
      case 'paused':
      case 'stopped':
        c = Colors.orange; label = '已暂停'; break;
      case 'pending':
        c = Colors.grey; label = '待执行'; break;
      default:
        c = Colors.grey; label = status.isEmpty ? '未知' : _zhFallback(status); break;
    }
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(width: 8, height: 8, decoration: BoxDecoration(color: c, shape: BoxShape.circle)),
        const SizedBox(width: 5),
        Text(label, style: TextStyle(fontSize: 12, color: c)),
      ],
    );
  }

  // 未识别状态兼中文兑底（不直显英文）。
  String _zhFallback(String s) {
    const map = {
      'cancelled': '已取消', 'canceled': '已取消', 'closed': '已关闭',
      'open': '未开始', 'waiting': '等待中', 'blocked': '已阻塞',
    };
    return map[s.trim().toLowerCase()] ?? '其他';
  }

  @override
  Widget build(BuildContext context) {
    final pal = ThemePalette.of(context);
    return Scaffold(
      appBar: AppBar(
        backgroundColor: Theme.of(context).colorScheme.surface,
        foregroundColor: Theme.of(context).colorScheme.onSurface,
        elevation: 0,
        title: const Text('任务', style: TextStyle(fontWeight: FontWeight.w600)),
        actions: [
          IconButton(onPressed: _load, icon: const Icon(Icons.refresh), tooltip: '刷新'),
        ],
      ),
      body: _loading
          ? Center(child: CircularProgressIndicator(color: kSeed))
          : _err.isNotEmpty
              ? Center(child: Text(_err, style: TextStyle(color: Colors.grey.shade500)))
              : _tasks.isEmpty
                  ? Center(child: Text('暂无任务', style: TextStyle(color: Colors.grey.shade500)))
                  : RefreshIndicator(
                      color: kSeed,
                      onRefresh: _load,
                      child: ListView.builder(
                        itemExtent: 64,
                        itemCount: _tasks.length,
                        itemBuilder: (_, i) {
                          final t = _tasks[i];
                          return Container(
                            decoration: BoxDecoration(border: Border(bottom: BorderSide(color: pal.divider))),
                            child: ListTile(
                              dense: true,
                              visualDensity: const VisualDensity(vertical: -1),
                              leading: Container(
                                width: 40, height: 40,
                                decoration: BoxDecoration(color: kSeed.withValues(alpha: 0.15), borderRadius: BorderRadius.circular(8)),
                                alignment: Alignment.center,
                                child: Icon(Icons.task_alt, color: kSeed, size: 22),
                              ),
                              title: Text(t.summary.isEmpty ? '任务 #${t.id}' : t.summary,
                                  maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: pal.text)),
                              subtitle: Text(t.activeStep.isEmpty ? '' : '当前：${t.activeStep}',
                                  maxLines: 1, overflow: TextOverflow.ellipsis,
                                  style: TextStyle(fontSize: 12, color: Colors.grey.shade500)),
                              trailing: _statusBadge(t.status),
                              onTap: () => Navigator.of(context).push(MaterialPageRoute(
                                builder: (_) => TaskDetailPage(task: t, host: widget.host),
                              )),
                            ),
                          );
                        },
                      ),
                    ),
    );
  }
}
