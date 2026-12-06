part of 'main.dart';

// 顶部运行态/连接态展示与周期刷新（拆出仅为控制 main.dart 行数，行为不变）。
extension MainStatus on DevicePageState {
  Phase get phase {
    if (_state == ConnState.offline || _state == ConnState.idle) return Phase.offline;
    if (_state == ConnState.connecting) return Phase.connecting;
    if (_speaking) return Phase.speaking;
    if (_sessionActive && _thinking) return Phase.thinking;
    if (_sessionActive && _recording) return Phase.listening;
    return Phase.online;
  }

  Color _stateColor() {
    switch (phase) {
      case Phase.offline: return Colors.redAccent;
      case Phase.connecting: return Colors.amber;
      case Phase.thinking: return const Color(0xFF8B5CF6);
      case Phase.speaking: return const Color(0xFFF97316);
      case Phase.listening: return const Color(0xFF3B82F6);
      case Phase.online: return Colors.green;
    }
  }

  String _stateText() {
    switch (phase) {
      case Phase.offline: return '已离线';
      case Phase.connecting: return '连接中';
      case Phase.thinking: return '思考中';
      case Phase.speaking: return '说话中';
      case Phase.listening: return '聆听中';
      case Phase.online: return '空闲';
    }
  }

  // 顶部卡片状态：连接就绪（online/thinking/speaking/listening）看员工实际运行态（与切换列表同源）；
  // 连接断开（offline/connecting）看连接态。就绪态按优先级综合：压缩中 > 思考中 > 运行中 > 空闲。
  (String, Color) _titleStatus() {
    final ready = phase == Phase.online || phase == Phase.thinking ||
        phase == Phase.speaking || phase == Phase.listening;
    if (ready) {
      final c = _client;
      if (c != null && c.compacting) return ('压缩中', const Color(0xFFF59E0B));
      if (c != null && c.thinking) return ('思考中', const Color(0xFFEAB308));
      final b = agentRunBadge(_agent?.status ?? '');
      if (b != null) return b;
      return ('空闲', Colors.green);
    }
    return (_stateText(), _stateColor());
  }

  // 轻量刷新顶部运行态：只拉 currentAgent 更新 _agent.status 并回灌 agentRunStatus，不重拉历史。
  // 与列表页同源同频（5s），保证两处状态一致（列表更准=服务端权威 status）。
  Future<void> _refreshStatus() async {
    if (_state != ConnState.online || _agentLoading) return;
    final api = _api ?? _mkApi();
    if (!api.configured) return;
    try {
      final a = await api.currentAgent();
      if (a == null || !mounted) return;
      final st = a.status.trim().toLowerCase();
      if (st == 'running' || st == 'idle') _client?.agentRunStatus = a.status;
      if (_agent?.status != a.status) setState(() => _agent = a);
    } catch (_) {}
  }
}
