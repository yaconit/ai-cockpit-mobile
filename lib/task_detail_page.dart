import 'package:flutter/material.dart';

import 'agent_api.dart';
import 'conn_diag.dart';
import 'list_api.dart';
import 'main.dart';
import 'theme_colors.dart';

/// 任务详情：该任务的执行步骤列表（序号 / 标题 / 执行员工 / 状态 / 结果摘要）。
class TaskDetailPage extends StatefulWidget {
  const TaskDetailPage({super.key, required this.task, this.host});
  final TaskInfo task;
  final DevicePageState? Function()? host;

  @override
  State<TaskDetailPage> createState() => _TaskDetailPageState();
}

class _TaskDetailPageState extends State<TaskDetailPage> {
  List<StepInfo> _steps = const [];
  Map<String, String> _agentName = const {}; // 员工 id → 中文名（agentName 存的是英文 id）。
  bool _loading = true;
  String _err = '';

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final api = await resolveListApi(widget.host);
    if (api == null) {
      if (mounted) setState(() { _loading = false; _err = '尚未配网，请先绑定设备'; });
      return;
    }
    try {
      // 员工 id→中文名映射（步骤 agentName 存英文 id，需映射）。
      try {
        final agents = await api.listAgents();
        final m = <String, String>{};
        for (final a in agents) { if (a.id.isNotEmpty) m[a.id] = a.name.isNotEmpty ? a.name : a.id; }
        if (mounted) _agentName = m;
      } catch (_) {}
      final list = await api.taskSteps(widget.task.id);
      if (mounted) setState(() { _steps = list; _loading = false; _err = ''; });
    } catch (e) {
      if (mounted) setState(() { _loading = false; _err = '步骤获取失败：$e'; });
    }
  }

  // 步骤状态：pending/in-progress/completed/failed/skipped。
  (Color, String) _stepStatus(String status) {
    final s = status.trim().toLowerCase();
    switch (s) {
      case 'in-progress':
      case 'running': return (kSeed, '执行中');
      case 'completed':
      case 'done': return (Colors.green, '已完成');
      case 'failed':
      case 'error': return (Colors.redAccent, '失败');
      case 'skipped': return (Colors.grey, '已跳过');
      case 'paused': return (Colors.orange, '已暂停');
      case 'pending': return (Colors.grey.shade400, '待执行');
      case 'cancelled':
      case 'canceled': return (Colors.grey, '已取消');
      case 'waiting': return (Colors.grey, '等待中');
      case 'blocked': return (Colors.orange, '已阻塞');
      default: return (Colors.grey, status.isEmpty ? '待执行' : '其他');
    }
  }

  @override
  Widget build(BuildContext context) {
    final pal = ThemePalette.of(context);
    return Scaffold(
      backgroundColor: pal.scaffoldBg,
      appBar: AppBar(
        backgroundColor: Theme.of(context).colorScheme.surface,
        foregroundColor: Theme.of(context).colorScheme.onSurface,
        elevation: 0,
        title: Text(widget.task.summary.isEmpty ? '任务 #${widget.task.id}' : widget.task.summary,
            style: const TextStyle(fontWeight: FontWeight.w600),
            maxLines: 1, overflow: TextOverflow.ellipsis),
        actions: [
          IconButton(onPressed: _load, icon: const Icon(Icons.refresh), tooltip: '刷新'),
        ],
      ),
      body: _loading
          ? Center(child: CircularProgressIndicator(color: kSeed))
          : _err.isNotEmpty
              ? Center(child: Text(_err, style: TextStyle(color: Colors.grey.shade500)))
              : _steps.isEmpty
                  ? Center(child: Text('暂无步骤', style: TextStyle(color: Colors.grey.shade500)))
                  : RefreshIndicator(
                      color: kSeed,
                      onRefresh: _load,
                      child: ListView.separated(
                        padding: const EdgeInsets.symmetric(vertical: 8),
                        itemCount: _steps.length,
                        separatorBuilder: (_, __) => Divider(height: 1, color: pal.divider),
                        itemBuilder: (_, i) {
                          final st = _steps[i];
                          final (c, label) = _stepStatus(st.status);
                          return ListTile(
                            dense: true,
                            visualDensity: const VisualDensity(vertical: -1),
                            leading: CircleAvatar(
                              radius: 14,
                              backgroundColor: c.withValues(alpha: 0.15),
                              child: Text('${st.stepIndex}', style: TextStyle(fontSize: 13, color: c, fontWeight: FontWeight.w700)),
                            ),
                            title: Text(st.title.isEmpty ? '步骤 ${st.stepIndex}' : st.title,
                                style: TextStyle(fontSize: 14, color: pal.text)),
                            subtitle: st.agentName.isNotEmpty
                                ? Text('执行：${_agentName[st.agentName] ?? st.agentName}',
                                    style: TextStyle(fontSize: 12, color: Colors.grey.shade500))
                                : null,
                            trailing: Text(label, style: TextStyle(fontSize: 12, color: c)),
                          );
                        },
                      ),
                    ),
    );
  }
}
