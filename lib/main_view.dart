part of 'main.dart';

// DevicePage 的 UI 渲染方法（引导页 / 聊天区 / 输入区 / 预览 / 头像）。
// 拆出仅为控制 main.dart 行数，行为不变。
extension MainView on DevicePageState {
  // 未连接：引导页
  Widget _buildDisconnected() {
    if (widget.fromList) {
      // 从员工列表进入：不弹扫码引导页，只显示连接状态 + 返回。
      final connecting = _state == ConnState.connecting;
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (connecting)
              const CircularProgressIndicator(color: kSeed)
            else
              Icon(Icons.link_off, size: 64, color: Colors.grey.shade400),
            const SizedBox(height: 16),
            Text(connecting ? '正在连接网关…' : '连接网关失败',
                style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600, color: ThemePalette.of(context).text)),
            const SizedBox(height: 8),
            Text(connecting ? '请稍候' : '请检查网关是否在线',
                style: TextStyle(fontSize: 13, color: Colors.grey.shade500)),
            const SizedBox(height: 16),
            if (!connecting)
              TextButton(onPressed: _connect, child: const Text('重试')),
            if (!connecting && !_hasPaired)
              TextButton(onPressed: _scan, child: const Text('扫码配网')),
            TextButton(
              onPressed: () => Navigator.of(context).maybePop(),
              child: const Text('返回'),
            ),
          ],
        ),
      );
    }
    return DisconnectedGuide(
      seed: kSeed,
      connecting: _state == ConnState.connecting,
      paired: _hasPaired,
      onScan: _scan,
      onRetry: _connect,
      log: _connLog,
    );
  }

  // 已连接：聊天消息流 + 底部输入区（输入区白底+顶部分隔线与正文区分）。
  // 只读模式（定时/任务/心跳会话）不显示底部输入区。
  Widget _buildConnected() {
    return Column(
      children: [
        _callBanner(),
        Expanded(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 12),
            child: _chatArea(),
          ),
        ),
        Container(
          width: double.infinity,
          decoration: BoxDecoration(
            color: ThemePalette.of(context).surface,
            border: Border(top: BorderSide(color: ThemePalette.of(context).divider)),
          ),
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
          child: SafeArea(top: false, child: _bottomActions()),
        ),
      ],
    );
  }

  // 通话状态条：原生 TelephonyCallback 推 ringing/offhook 时显示，idle 时不占位。
  Widget _callBanner() {
    final cs = _client?.callState ?? 'idle';
    if (cs == 'idle') return const SizedBox.shrink();
    final ringing = cs == 'ringing';
    final label = ringing ? '通话中：响铃' : '通话中：已接通';
    final color = ringing ? const Color(0xFFFFB300) : const Color(0xFF2E7D32);
    return Container(
      width: double.infinity,
      color: color,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      child: Row(
        children: [
          const Icon(Icons.call, color: Colors.white, size: 18),
          const SizedBox(width: 8),
          Text(label, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w600)),
        ],
      ),
    );
  }

  // 头像 URL host 改写：库里 avatar 常存 http://127.0.0.1:<port>/uploads/...，
  // 手机上 127.0.0.1 指向手机自身加载不到。把 host 与端口都换成已连的网关 host:port
  // （扫码 URL 里那个 port，与 WS 同端口；网关也 serve /uploads，31002 主 API 不对外）。
  // path /uploads/<file> 不动。已是局域网/公网/data URI/emoji 不动。
  Widget _agentAvatar(AgentInfo a, double size) => buildAgentAvatar(
        a,
        size,
        kSeed,
        resolveAvatarUrl(
          a.avatar,
          _liveHost.isNotEmpty ? _liveHost : _host.text.trim(),
          _livePort != 0 ? _livePort : int.tryParse(_port.text.trim()),
        ),
      );

  // 中间聊天区：网关逐句 subtitle + 逐张 image 累积成一条条气泡（AI 回复左对齐），可上下滚动，新消息自动滚到底。
  Widget _chatArea() {
    final items = _chatItems;
    final hint = switch (phase) {
      Phase.thinking => '思考中…',
      Phase.speaking => '正在说话…',
      Phase.listening => '聆听中…请说话',
      Phase.offline => '已离线',
      Phase.connecting => '连接中…',
      _ => _historyLoading ? '加载中…' : '暂无消息',
    };
    return ChatArea(
      key: ValueKey(_agent?.id ?? 'none'),
      items: items,
      emptyHint: hint,
      seed: kSeed,
      onTapVideo: _previewVideo,
      onTapImage: _previewImage,
      onTapAudio: (it) => _client?.toggleVoicePlayback(it),
      mediaUrl: (p) => _client?.mediaUrl(p) ?? '',
      askAI: _askAI,
      speaking: _speaking,
      // 上拉刷新：到底后继续上滑重拉当前会话历史（replace 清空重灌，拿服务端最新）。
      onRefresh: () => _loadHistory(_mkApi(), force: true, replace: true, sessionId: _openSessionId),
    );
  }

  Future<void> _previewVideo(String url) async {
    await Navigator.of(context).push(MaterialPageRoute(
      fullscreenDialog: true,
      builder: (_) => VideoPlayerPage(url: url),
    ));
    // 视频页 ExoPlayer 会抢走音频焦点中断录音；返回后若连续会话仍开则重开采集。
    if (mounted) _client?.resumeCapture();
  }

  void _previewImage(Uint8List bytes) {
    Navigator.of(context).push(MaterialPageRoute(
      fullscreenDialog: true,
      builder: (ctx) => Scaffold(
        backgroundColor: Colors.black,
        body: GestureDetector(
          onTap: () => Navigator.of(ctx).pop(),
          child: InteractiveViewer(
            maxScale: 5,
            child: Center(child: Image.memory(bytes, fit: BoxFit.contain)),
          ),
        ),
      ),
    ));
  }

  // 底部操作行：一行两个圆钮（通话 / 拍照），每个按钮下方各自一行文字标签。
  // 通话按钮下方显示当前状态（思考中/空闲/聆听中等），拍照按钮下方显示「拍照」。
  // 文字发送：走 talk_text 上行（sendText 内部加右气泡+去重）。离线先重连。
  Future<void> _sendText() async {
    if (_compacting) { _snack('正在压缩会话上下文…'); return; }
    final t = _text.text.trim();
    if (t.isEmpty) return;
    final c = _client;
    if (c == null || !c.online) {
      await _connect();
      return;
    }
    await c.sendText(t);
    _text.clear();
  }

  Widget _bottomActions() {
    return ChatInputBar(
      key: _inputKey,
      voicePttButton: this._voicePttButton(),
      controller: _text,
      onSend: _sendText,
      onPhoto: _takePhoto,
      compacting: _compacting,
      onBlocked: () => _snack('正在压缩会话上下文…'),
    );
  }

  // 「问AI」：把选中文本填入输入框并切到文字模式，用户可编辑后手动发送。
  void _askAI(String sel) {
    _text.text = sel;
    _text.selection = TextSelection.collapsed(offset: sel.length);
    _inputKey.currentState?.setVoiceMode(false);
  }
}
