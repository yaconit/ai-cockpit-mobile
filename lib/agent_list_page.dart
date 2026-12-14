import 'dart:async';

import 'package:flutter/material.dart';

import 'agent_api.dart';
import 'agent_picker.dart';
import 'conn_diag.dart';
import 'device_bubbles.dart';
import 'list_api.dart';
import 'main.dart';

/// 首页「员工」标签：直接复用「切换对话员工」那套组件（搜索 + 左右两栏分组 + 状态徽标），
/// 以整页模式嵌入。点员工进入聊天页（DevicePage）。凭证从 SharedPreferences 读（与配网下发同源）。
class AgentListPage extends StatefulWidget {
  const AgentListPage({super.key, this.onSelect, this.host});
  // 点员工回调（壳层复用常驻连接切绑定）。null = 自己 push 聊天页。
  final void Function(AgentInfo a)? onSelect;
  // 提供常驻聊天页 state（连接层）：复用其 publicApi（隧道下 host:port = tsnet 转发，与 ws 同通道）。
  final DevicePageState? Function()? host;

  @override
  State<AgentListPage> createState() => AgentListPageState();
}

class AgentListPageState extends State<AgentListPage> {
  List<AgentInfo> _agents = const [];
  bool _loading = true;
  String _err = '';
  String _host = '';
  int _port = 31003;
  // 员工搜索：按名称/职位过滤。
  bool _searching = false;
  final TextEditingController _q = TextEditingController();

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _q.dispose();
    super.dispose();
  }

  bool _busy = false;

  // 外部（切项目后）主动刷新员工列表。
  Future<void> refresh() => _load();

  Future<void> _load() async {
    if (_busy) return;
    _busy = true;
    try {
      final api = await resolveListApi(widget.host);
      if (api == null || !api.configured) {
        if (mounted) setState(() { _loading = false; _err = '尚未配网，请先绑定设备'; });
        return;
      }
      _host = api.host;
      _port = api.port;
      try {
        final list = await api.listAgents();
        if (mounted) setState(() { _agents = list; _loading = false; _err = ''; });
      } catch (e) {
        if (mounted) setState(() { _loading = false; _err = '员工列表获取失败：$e'; });
      }
    } finally {
      _busy = false;
    }
  }

  Widget _avatar(AgentInfo a, double size) => buildAgentAvatar(
        a,
        size,
        kSeed,
        resolveAvatarUrl(a.avatar, _host, _port),
      );

  void _openChat(AgentInfo a) {
    if (widget.onSelect != null) {
      widget.onSelect!(a);
      return;
    }
    Navigator.of(context).push(MaterialPageRoute(builder: (_) => const DevicePage()));
  }

  // 搜索过滤：按查询词过滤员工（名称/职位，大小写不敏感）。
  List<AgentInfo> _filtered() {
    final kw = _q.text.trim().toLowerCase();
    if (kw.isEmpty) return _agents;
    return _agents.where((a) =>
        a.name.toLowerCase().contains(kw) || a.roleName.toLowerCase().contains(kw)).toList();
  }

  @override
  Widget build(BuildContext context) {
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
            : const Text('员工', style: TextStyle(fontWeight: FontWeight.w600)),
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
              : RefreshIndicator(
                  color: kSeed,
                  onRefresh: _load,
                  child: AgentPicker(
                    agents: _filtered(),
                    currentId: null,
                    seed: kSeed,
                    avatarBuilder: _avatar,
                    fullscreen: true,
                    showSearch: false,
                    onSelect: _openChat,
                  ),
                ),
    );
  }
}
