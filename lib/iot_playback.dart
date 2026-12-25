part of 'iot_device_client.dart';

// IotDeviceClient 的 TTS 播放链（按句段播放 + 用户说话避让 + 采样率校准）。
// 拆出仅为控制主文件行数，行为与对外接口不变。
extension IotPlayback on IotDeviceClient {
  // 播报回声保护：正在播 TTS（_playing）或刚播完仍在拖尾保护窗（1.5s）内 → 视为播报中，
  // 采集不上行防回采。但用户正在起句（_inUtterance）时立即解除，保证真人打断后语音正常上行。
  bool _ttsProtectActive() {
    if (_inUtterance) return false;
    if (_playing) return true;
    final last = _lastTtsActiveMs;
    return last > 0 && DateTime.now().millisecondsSinceEpoch - last < 1500;
  }

  void _startPlayLoop() {
    if (_playLoopStarted) return;
    _playLoopStarted = true;
    _playLoop();
  }

  Future<void> _playLoop() async {
    await for (final item in _segCtl.stream) {
      final seg = item.$1;
      final gen = item.$2;
      if (_interrupted) { debugPrint('[PLAY] drop interrupted segBytes=${seg.length} qLeft=${_sentenceQueue.length}'); continue; }
      if (gen != _playGen) { debugPrint('[PLAY] drop stale-gen segBytes=${seg.length} gen=$gen cur=$_playGen'); continue; } // 中断后入队的旧段：发新消息复位 _interrupted 也不播
      await _waitNotSpeaking(); // 用户正在说话时不播 TTS，等 utterance 结束再播
      while (_voicePlaying) { // 语音消息回放中：与 TTS 共用 _player，等回放完再播 TTS
        await Future.delayed(const Duration(milliseconds: 200));
      }
      if (_interrupted) { debugPrint('[PLAY] drop interrupted2 segBytes=${seg.length} qLeft=${_sentenceQueue.length}'); continue; }
      if (gen != _playGen) { debugPrint('[PLAY] drop stale-gen2 segBytes=${seg.length} gen=$gen cur=$_playGen'); continue; }
      if (ttsMuted) { debugPrint('[PLAY] drop muted segBytes=${seg.length} qLeft=${_sentenceQueue.length}'); continue; } // 全局静音：丢弃该 TTS 段不播（字幕已在 subtitle 帧独立上屏，不受影响）
      // 无配对句文本（_sentenceQueue 空）= 旧轮残留/孤儿 PCM（core speak 保证 speak_text 先于 PCM，
      // 新轮必有配对；旧轮 speak_text 已被 _turnAborted 丢弃只剩 PCM）→ 丢弃不播。
      if (_sentenceQueue.isEmpty) { debugPrint('[PLAY] drop orphan segBytes=${seg.length}'); continue; }
      try {
        await _playSegment(seg);
      } catch (_) {}
    }
  }

  // 用户说话期间不播 TTS，避免盖过用户。判据：_inUtterance=true，或最近 1.5s 内有语音活动
  // （覆盖句中自然停顿被 VAD 收束置 _inUtterance=false、但用户马上又继续说的空窗）。
  // 带上限防用户长时间不停说时 TTS 无限堆积。
  Future<void> _waitNotSpeaking({Duration maxWait = const Duration(seconds: 15)}) async {
    final deadline = DateTime.now().add(maxWait);
    bool userActive() {
      if (_inUtterance) return true;
      final last = _lastVoiceActiveMs;
      return last > 0 && DateTime.now().millisecondsSinceEpoch - last < 1500;
    }
    while (userActive() && DateTime.now().isBefore(deadline)) {
      await Future.delayed(const Duration(milliseconds: 200));
    }
  }

  // 一次性播完整段裸 PCM（codec pcm16 + fromDataBuffer，走文件/buffer 播放，不经流式 feed）。
  // whenFinished 回调播完；Completer 等待，带超时防单段卡死拖垮整链。
  // 按句文本匹配当前列表里该句所属的气泡（归一化包含，取最后一个命中）。
  ChatItem? _findBubbleForSentence(String spoken) {
    final n = spoken.replaceAll(RegExp(r'[\s\p{P}\p{S}]', unicode: true), '');
    if (n.isEmpty) return null;
    ChatItem? hit;
    for (final it in chatItems) {
      if (!it.isText || it.isUser) continue;
      if (it.text.replaceAll(RegExp(r'[\s\p{P}\p{S}]', unicode: true), '').contains(n)) hit = it;
    }
    return hit;
  }

  Future<void> _playSegment(Uint8List pcm) async {
    if (_disposed || pcm.isEmpty || _interrupted) return;
    _hlClearTimer?.cancel(); // 新段开播：取消上一段播完排的清高亮兜底
    await _refreshOutputRate();
    final rate = outputRate;
    _pendingSegs++;
    _playing = true;
    speaking = true;
    _lastTtsActiveMs = DateTime.now().millisecondsSinceEpoch;
    // 本段语音开播：从配对队列取队首，高亮对应字幕句（读到哪句高亮哪句）。
    ChatItem? curItem;
    int curIdx = -1;
    if (_sentenceQueue.isNotEmpty) {
      final spoken = _sentenceQueue.removeAt(0);
      // 按句文本内容匹配当前列表里该句所属气泡（不依赖入队时绑的气泡引用，避免多气泡轮错位）。
      curItem = _findBubbleForSentence(spoken);
      if (curItem != null) {
        curIdx = curItem.sentences.isEmpty ? 0 : curItem.sentences.length - 1;
        // 整框高亮：只让当前播报的气泡亮，先清其它所有气泡的 highlight。
        for (final it in chatItems) {
          if (it != curItem && it.highlight != -1) it.highlight = -1;
        }
        curItem.highlight = curIdx;
      }
    }
    debugPrint('[PLAY] segBytes=${pcm.length} takeIdx=$curIdx qLeft=${_sentenceQueue.length}');
    _notify();
    final done = Completer<void>();
    try {
      // 裸 PCM 先转 WAV（header 带真实 sampleRate），再用 pcm16WAV 播：
      // ExoPlayer 读 WAV header 里的采样率按真实率播，避开裸流非 16k 变调。
      final wav = await flutterSoundHelper.pcmToWaveBuffer(
        inputBuffer: pcm,
        numChannels: 1,
        sampleRate: rate,
        codec: Codec.pcm16,
      );
      await _player.openPlayer();
      await _player.startPlayer(
        codec: Codec.pcm16WAV,
        fromDataBuffer: wav,
        numChannels: 1,
        sampleRate: rate,
        whenFinished: () {
          if (!done.isCompleted) done.complete();
        },
      );
      final durMs = pcm.length ~/ 2 * 1000 ~/ rate;
      await done.future.timeout(Duration(milliseconds: durMs + 4000));
    } catch (_) {
      try { await _player.stopPlayer(); } catch (_) {}
    } finally {
      // 不在单段播完时清高亮：段间有空窗时 _pendingSegs 会短暂归 0，清高亮会致「第二句高亮消失」。
      // 高亮持续到下一段开播自然覆盖（连续移动）；本轮结束由 reply_end 帧统一清。
      _pendingSegs--;
      if (_pendingSegs <= 0) {
        _playing = false;
        speaking = false;
        _lastTtsActiveMs = DateTime.now().millisecondsSinceEpoch;
        _notify();
        // 语音全部播完（无待播段且配对队列已空）：延时清高亮。连续会话 core 不推 reply_end，
        // 靠本兜底收尾高亮；下一段开播会 cancel。留 1500ms 缓冲避开段间空窗。
        if (_sentenceQueue.isEmpty) {
          _hlClearTimer?.cancel();
          _hlClearTimer = Timer(const Duration(milliseconds: 1500), _clearHighlight);
        }
      }
    }
  }

  // 每段播放前校准 outputRate：主公后台改设备采样率后，移动端不会自动重拉，
  // 不校准会一直用旧值播高采样率 PCM → 变调发虚。段=按句，频率低。
  Future<void> _refreshOutputRate() async {
    final api = AgentApi(host: host, port: port, deviceId: deviceId, token: token);
    if (!api.configured) return;
    try {
      final a = await api.currentAgent();
      if (a != null && a.outputRate > 0) outputRate = a.outputRate;
    } catch (_) {}
  }
}
