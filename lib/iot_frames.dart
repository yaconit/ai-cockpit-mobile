part of 'iot_device_client.dart';

// IotDeviceClient 的下行帧处理（_onFrame 分流 + _onText 各帧类型 switch + PCM 入队）。
// 拆出仅为控制主文件行数，行为与对外接口不变（纯搬迁）。
extension IotFrames on IotDeviceClient {
  void _onFrame(dynamic frame) {
    lastRxMs = DateTime.now().millisecondsSinceEpoch;
    if (frame is String) {
      _onText(frame);
    } else if (frame is List<int>) {
      _enqueuePcm(Uint8List.fromList(frame));
    }
  }

  // 实时流帧是否属于当前绑定员工：core 转推 subtitle/reply_start 带 agentId 时，丢弃非当前员工的在途流
  // （切员工时间窗内旧员工 A 仍在推的流会按旧 cur_session 推来，防 A 消息串到 B）。core 未带 agentId 时不过滤（向后兼容）。
  bool _frameForCurrentAgent(Map<String, dynamic> v) {
    final aid = v['agentId'] as String?;
    if (aid == null || aid.isEmpty) return true;
    if (currentAgentId.isEmpty) return true;
    return aid == currentAgentId;
  }

  // 收到 TTS 帧先攒进当前段；连续 600ms 无新帧即认为该段推完，入队待播。
  void _enqueuePcm(Uint8List pcm) {
    if (_turnAborted) return; // 旧轮在途 PCM（切回后补推）直接丢弃，不攒不入队。
    _curSeg.add(pcm);
    _segFlushTimer?.cancel();
    _segFlushTimer = Timer(const Duration(milliseconds: 600), _flushSeg);
  }

  void _flushSeg() {
    if (_curSeg.isEmpty) return;
    // 打断后不入队（覆盖所有 _flushSeg 调用点）：清掉攒的尾句 PCM，防 reply_end 复位后 _playLoop 播出。
    if (_interrupted || _turnAborted) {
      try { _curSeg.clear(); } catch (_) {}
      return;
    }
    final seg = _curSeg.takeBytes();
    _segCtl.sink.add((seg, _playGen));
  }

  void _dumpTail() {
    final n = chatItems.length;
    final tail = n <= 6 ? chatItems : chatItems.sublist(n - 6);
    for (var i = 0; i < tail.length; i++) {
      final it = tail[i];
      final t = it.text;
      debugPrint('[DUMP] #$i user=${it.isUser} seq=${it.seq} textLen=${t.length} sentCnt=${it.sentences.length} text=${t.length < 20 ? t : t.substring(0, 20)}');
    }
  }

  void _onText(String raw) {
    final Map<String, dynamic> v;
    try {
      v = jsonDecode(raw) as Map<String, dynamic>;
    } catch (_) {
      return;
    }
    switch (v['t']) {
      case 'ping':
        _send({'t': 'pong'});
        break;
      case 'cmd':
        _handleCmd(v);
        break;
      case 'notice':
        break;
      case 'reply_start':
        // 网关每条 assistant 消息边界推一次 reply_start = 气泡边界：每个 reply_start 开一个新气泡，
        // 与 PC 端每条 assistant 消息一个气泡对齐（core 一轮多工具轮会发多个 reply_start = 多个气泡）。
        if (!_frameForCurrentAgent(v)) break;
        debugPrint('[BUBBLE] reply_start -> new bubble');
        for (var i = chatItems.length - 3; i < chatItems.length; i++) {
          if (i < 0) continue;
          final it = chatItems[i];
          debugPrint('[RSDUMP] #$i user=${it.isUser} seq=${it.seq} textLen=${it.text.length} sentCnt=${it.sentences.length}');
        }
        _newBubblePending = true;
        // 新轮 reply_start：解除轮压制（发新消息/切会话置的 _turnAborted），本轮起 speak_text/PCM 正常播。
        _turnAborted = false;
        // 不在 reply_start 复位 _interrupted：abort 未调（只停播报不停生成），网关本轮会继续推段，
        // 本轮内多次 running→reply_start 会误复位打断致延续播报。打断持续到本轮 reply_end 复位。
        if (agentRunStatus != 'running') {
          agentRunStatus = 'running';
          _notify();
        }
        break;
      case 'reply_end':
        // 本轮回复结束（权威信号）：统一走 _endTurn（复位打断 + 清高亮 + 置 idle）。
        debugPrint('[FRM] reply_end');
        _endTurn();
        break;
      case 'agent_status':
        // core 在 session_status running 时推 running（思考/调工具阶段，早于出文字），结束推 idle。
        final st = (v['status'] as String?)?.trim() ?? '';
        debugPrint('[FRM] agent_status st=$st');
        if (st == 'running') {
          if (agentRunStatus != 'running') {
            agentRunStatus = 'running';
            _notify();
          }
        } else {
          // idle：部分轮 core 不推 reply_end，agent_status idle 作为一轮结束的兑底信号，同样走 _endTurn。
          _endTurn();
        }
        break;
      case 'subtitle':
        // token 字幕流：不 trim——token 是原文切片，边界空白（换行/标题空格/列表标记）必须保留，
        // 否则拼接后 markdown 结构被破坏（流式渲染错乱，重进走 history 完整 text 才正常）。
        if (!_frameForCurrentAgent(v)) break;
        final text = v['text'] as String? ?? '';
        if (text.isNotEmpty) {
          // token 字幕流：只负责气泡全文实时显示（_appendText 累积）。
          // 不切 PCM 段：段边界严格 = speak_text 边界（句边界），subtitle 是 token 碎片与 PCM 不同链路，
          // 在此切段会切出无对应句子的段 → PCM 段数 > 句子数 → 播放时两队列错位、高亮跑错气泡。
          _appendText(text);
          _notify();
        }
        break;
      case 'speak_text':
        // 整句语音文本：不进气泡、不显示、不建气泡。仅用于 PCM 切段边界 + 高亮定位（_sentenceQueue）。
        final stext = (v['text'] as String?)?.trim() ?? '';
        if (stext.isNotEmpty && !_turnAborted) {
          // speak 阶段句边界=PCM 段边界：切上一段 PCM（token 流阶段无 PCM，此处才切）。
          _segFlushTimer?.cancel();
          _flushSeg();
          if (!_interrupted && !ttsMuted) {
            _sentenceQueue.add(stext);
          }
        }
        break;
      case 'user_text':
        var text = (v['text'] as String?)?.trim() ?? '';
        // 图片投会话时 core 喂模型的正文是 [[IMG:n]] 占位符（图片本体另走 image 帧）。
        // 实时转推回设备时若原样渲染会多出一个「[[IMG:0]]」文字气泡，与历史路径（history_parse 剥占位符）对齐：
        // 先剥掉 [[IMG:n]]，剥完为空（纯图片消息）就不渲染文字气泡。
        text = text.replaceAll(RegExp(r'\[\[IMG:\d+\]\]'), '').trim();
        // _isDupSent 有副作用（命中即从队列消费），只能调一次；调两次会第二次队列已空误判不重复→双气泡。
        final dup = _isDupSent(text);
        debugPrint('[FRM] user_text len=${text.length} dup=$dup');
        if (text.isNotEmpty && !dup) {
          // PC 端真人发的用户消息到达=新轮边界：打断当前播报（停当前段+压制旧轮），
          // 与本地 sendText 一致。dup=true 是本端自己发的回推，sendText 已打断，不重复。
          _resetForNewTurn();
          _appendText(text, isUser: true);
          _notify();
        }
        break;
      case 'image':
        final b64 = (v['data'] as String?)?.trim() ?? '';
        if (b64.isEmpty) break;
        try {
          chatItems.add(ChatItem.image(base64Decode(b64)));
          if (chatItems.length > 60) chatItems.removeAt(0);
          _notify();
        } catch (_) {}
        break;
      case 'audio':
        final b64 = (v['data'] as String?)?.trim() ?? '';
        print('[audio] recv frame b64len=${b64.length} mime=${v['mime']}');
        if (b64.isEmpty) break;
        try {
          final mime = (v['mime'] as String?)?.trim() ?? 'audio/wav';
          chatItems.add(ChatItem.audio(base64Decode(b64), mime));
          if (chatItems.length > 60) chatItems.removeAt(0);
          print('[audio] bubble added chatItems=${chatItems.length}');
          _notify();
        } catch (e) { print('[audio] decode/add failed: $e'); }
        break;
      case 'video':
        final rel = (v['url'] as String?)?.trim() ?? '';
        if (rel.isEmpty) break;
        // 网关回的是 /uploads/<rel> 相对路径，拼成已连网关 host:port 的绝对 http URL（避开 127.0.0.1 坑）。
        final url = rel.startsWith('http') ? rel : 'http://$host:$port$rel';
        chatItems.add(ChatItem.video(url));
        if (chatItems.length > 60) chatItems.removeAt(0);
        _notify();
        break;
      case 'group_msg':
        _onGroupMsg(v);
        break;
      case 'row_id':
        // 落盘权威行 seq（core persist_round_msgs 落盘后补推）：按到达顺序回填实时气泡 seq，
        // 供 loadHistory 按 seq 精确去重。assistant→第一个未标记 assistant 气泡；user→最近一个未标记 user 气泡。
        final role = (v['role'] as String?)?.trim() ?? '';
        final sq = (v['seq'] as num?)?.toInt() ?? -1;
        if (sq >= 0) _markSeq(role, sq);
        debugPrint('[ROWID] role=$role seq=$sq');
        break;
      case 'compacting':
        // 顶层压缩状态帧（core token_subscriber 转推 {"t":"compacting","on":bool}）：
        // 压缩中置灰输入、顶部显「压缩中」。与 _handleControl 里 op=compacting 不同源（那是 cmd 内）。
        final on = (v['on'] as bool?) ?? false;
        if (compacting != on) { compacting = on; _notify(); }
        break;
      case 'agents_changed':
        // core 广播：任意员工运行态变化，列表页据此刷新状态。
        onAgentsChanged?.call();
        break;
      case 'project_switch':
        // core 广播：全局激活项目变化（PC 端切了项目），移动端刷新列表与会话。
        onProjectSwitch?.call();
        break;
      case 'err':
        break;
    }
  }
}
