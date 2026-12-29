import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';
import 'package:flutter/services.dart';
import 'package:flutter_sound/flutter_sound.dart';
import 'package:record/record.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

import 'agent_api.dart';
import 'chat_item.dart';
import 'history_parse.dart';
import 'ws_url.dart';

export 'chat_item.dart';

part 'iot_playback.dart';
part 'iot_history.dart';
part 'iot_reconnect.dart';
part 'iot_frames.dart';
part 'iot_group.dart';
part 'iot_upload.dart';
part 'iot_cmd.dart';
part 'iot_call.dart';

enum ConnState { idle, connecting, online, offline }

/// 移动端作为「软设备」接入 IoT 网关：复用 ESP32 同一 WS 协议与 iot_devices/iot_routes。
/// 协议（取证自 core/src/iot）：
///   连接 GET /device/ws?id=&token= ；首帧必须 hello(caps/ip/fw/chip)
///   上行 talk_start → 二进制 PCM16@16k/mono 分帧 → talk_end ；state/ack/pong
///   下行 cmd(JSON op+args)/ping(回 pong)/二进制=raw PCM16@16k/mono（TTS 回播，非 MP3）
class IotDeviceClient {
  IotDeviceClient({
    required this.host,
    required this.port,
    required this.deviceId,
    required this.token,
    this.caps = const ['volume', 'state', 'think', 'send_sms', 'dial', 'list_sms', 'phone_control', 'contacts', 'contacts_write'],
    this.onAuthFail,
    this.onAgentsChanged,
    this.onProjectSwitch,
    List<ChatItem>? sharedChatItems,
  }) : chatItems = sharedChatItems ?? <ChatItem>[];

  final String host;
  final int port;
  final String deviceId;
  final String token;
  final List<String> caps;
  // 鉴权失败（凭证无效）时回调一次（UI 提示重新配对）。
  final void Function()? onAuthFail;
  // core 广播 agents_changed 帧（任意员工运行态变化）时回调：列表页据此刷新状态。
  final void Function()? onAgentsChanged;
  // core 推 project_switch 帧（PC 端切换了全局激活项目）时回调：main 刷新会话 + 通知列表刷新。
  final void Function()? onProjectSwitch;

  WebSocketChannel? _ws;
  StreamSubscription? _sub;
  final AudioRecorder _rec = AudioRecorder();
  final FlutterSoundPlayer _player = FlutterSoundPlayer();
  // 攒段播放：网关按句流式推 PCM，收束成整段后一次性 startPlayer(fromDataBuffer) 播，
  // 不经 feedUint8FromStream 流式喂入（Android AudioTrack releaseBuffer 越界 native crash）。
  final _segCtl = StreamController<(Uint8List, int)>();
  bool _playLoopStarted = false;
  final BytesBuilder _curSeg = BytesBuilder(copy: false);
  Timer? _segFlushTimer;
  int _pendingSegs = 0;
  // PCM 段代际：中断时 ++，已入队未播的旧段取出时 gen 不匹配即丢弃（不依赖 _interrupted 复位时机，防发新消息后旧段泄漏播出）。
  int _playGen = 0;
  // 语音全播完后的清高亮兜底定时器：连续会话里 core session_status 一直 running 不转 idle、不推 reply_end，
  // _endTurn 不触发致高亮残留。播完（_pendingSegs==0 且 _sentenceQueue 空）后延时清；新段开播即取消。
  Timer? _hlClearTimer;

  ConnState state = ConnState.idle;
  // 最近收到任一下行帧的毫秒时间戳（网关每 15s 推 ping）。供 resumed 健康判定：online 且近期有下行 = 连接活着，不重建。
  int lastRxMs = 0;
  // 探活定时器：连上后周期检查 lastRxMs，超阈值无下行判半开死主动重连（onDone 不触发时兼底）。
  Timer? _probeTimer;
  bool thinking = false;
  // 会话上下文压缩中（core 推 compacting 帧）：置灰输入、禁上行发送，与 PC 同步。
  bool compacting = false;
  /// 员工运行态（随网关 reply_start/reply_end 推送刷新）：running/idle。设备 WS 收不到 session_status，
  /// 用回复边界 reply_start(开始回复=运行中)/reply_end(回复结束=空闲) 驱动，供顶部卡片与列表同源。
  String agentRunStatus = 'idle';
  /// 聊天流：网关逐句推 subtitle + 逐张推 image，按到达序累积成一条条气泡（一轮回复多句合并成一个文本气泡）。
  final List<ChatItem> chatItems;
  /// 群聊流（独立于单聊 chatItems）：group_msg 帧按 seq 累积。群聊页读此列表。
  final List<ChatItem> groupItems = <ChatItem>[];
  /// 当前订阅的群 id（0=未订阅）。切换群时先退订旧的再订新的。
  int _subscribedGroupId = 0;
  /// 当前订阅的单聊会话 key（agent:main / heartbeat:xxx:main / task:xxx 等）。打开哪条会话就上报哪条；
  /// core 据此定位发消息落点与实时流转推（同一员工多会话不串台）。空=未上报（core 默认 agent:main）。
  String _subscribedSessionKey = '';
  String _subscribedSessionId = '';
  /// 当前绑定员工 id：切换员工瞬间到 core 收到新 subscribeSession 有时间窗，期间旧员工在途实时流
  /// （subtitle/reply_start）仍会按旧 cur_session 推来。core 转推帧带 agentId，本端据此丢弃非当前员工的流。
  String currentAgentId = '';
  /// 待显示字幕缓存：subtitle 帧到达先入此队，等对应 PCM 段 _playSegment 真正开播时才按序刷进 chatItems，
  /// 保证字幕与语音逐句同步（播哪句出哪句）。
  final List<String> _pendingSubs = [];
  /// 字幕→语音段配对队列：subtitle 到达时记录 (气泡, 句下标)，语音段开播时按序取出高亮该句。
  final List<String> _sentenceQueue = [];
  /// 用户起句（发 talk_start）置 true：下一句 AI 文本开新气泡（轮边界），一轮内多句合并。
  bool _newBubblePending = false;
  /// TTS 输出采样率（Hz）：由 main.dart 从 /device/agent 的 outputRate 推入，播放器按它初始化。
  /// 0/未设时回退 16000。采集上行固定 16000，不受此影响。
  int outputRate = 16000;
  /// 麦克风已开启（连续会话进行中）。采集拦门唯一：TTS 播放中（_playing）丢弃，其余（含 thinking）皆可采集。
  bool recording = false;
  /// 全局 TTS 自动播报总开关：true=静音（丢弃网关推来的 TTS 段不播），字幕照常显示（字幕独立上屏）。
  /// 与单条语音气泡回放（toggleVoicePlayback）无关；不影响麦克风采集。
  bool ttsMuted = false;
  int volume = 100;

  /// 通话状态（原生 TelephonyCallback 推）：idle / ringing / offhook。
  String callState = 'idle';
  StreamSubscription<dynamic>? _callSub;

  /// 连续对话：true = 静音自动收束 + 答完自动续听（对齐 ESP32）
  bool continuous = false;
  /// 连续会话是否开启（用户点麦克风开、再点关；关后不再采集）
  bool sessionActive = false;
  StreamSubscription<Uint8List>? _recSub;

  // VAD（本地静音收束）：PCM16 RMS 阈值与静音时长
  static const int _vadStartRms = 800;   // 高于此视为开始说话；收束判据也用此阈（rms<800 即算不再发声）
  static const int _silenceMs = 2000;    // 开始说话后连续静音 2s 即自动收束
  // 起句防噪：要求连续人声累计时长达标才起句（单帧 rms 尖峰的环境噪音不起句/不打断播报）。
  static const int _vadStartMs = 250;    // 连续过阈累计 ≥250ms 才视为真人起句
  int _voiceRunMs = 0;                   // 连续过阈累计时长（不过阈即清零）
  // 起句预缓冲（pre-roll）：起句前攒最近音频，起句时连同预缓冲一起上行，保住开头一两个字。
  final List<Uint8List> _preRoll = [];
  int _preRollMs = 0;
  static const int _preRollMaxMs = 800;
  // 上行能量门控（滞回+拖尾）：起句后只把人声范围内的 chunk 上行给 ASR，低于门的背景杂音不上行。
  static const int _uplinkRms = 600;      // 上行门（低于起句阈 800，保人声轻音/尾音）
  static const int _uplinkHangoverMs = 450; // 低于门后仍上行 450ms（覆盖词间自然停顿），超过即停上行
  bool _uplinkActive = false;
  int _uplinkSilentMs = 0;
  bool _inUtterance = false;             // 正在说一句（已发 talk_start）
  int _silenceAccumMs = 0;
  /// 最近一次语音活动（rms 过起句阈）的时间戳 ms：防句中停顿收束后 TTS 误插。
  int _lastVoiceActiveMs = 0;
  // 回声自录防护：TTS 播放期间（含尾帧后 1.5s）丢弃麦克风数据，不上传不参与 VAD。
  bool _playing = false;

  /// 播报拖尾静默截止时刻（毫秒）：每段 TTS 播完置 now+窗口，窗口内麦克风 chunk 一律丢弃
  /// （不跑 VAD、不上行），专治段间空窗里喇叭余音/房间混响被回采误判起句。仅 TTS 播报路径设。
  int _echoHoldUntilMs = 0;
  bool get _echoHoldActive => DateTime.now().millisecondsSinceEpoch < _echoHoldUntilMs;
  /// 当前是否正在说一句（含长按单次说话中）。
  bool get inUtterance => _inUtterance;
  /// 单次说话（长按）手动采集：true 时 stream 直接上行不走 VAD 自动收束。
  bool _manualCapture = false;
  /// 本次长按是否新开了会话（beginManualTalk 调 startTalk 置 sessionActive）：
  /// 若是，endManualTalk 发完要停麦收 sessionActive 回待机，不残留连续态。
  bool _manualOpenedSession = false;
  /// 正在本地回放音频消息：与 TTS 共用 _player，需串行，_playLoop 取段时等此标志清除。
  bool _voicePlaying = false;
  /// 语音消息回放是否处于暂停（供 UI 切图标与再次点击恢复）。
  bool voicePaused = false;
  bool get voicePlaying => _voicePlaying;
  /// 用户主动打断播报：置位后 _playLoop 丢弃已入队未播的段、_playSegment 不再起播，
  /// 直到下一轮 reply_start 复位（新一轮开始）。
  bool _interrupted = false;
  /// 轮压制：发新消息/切会话置 true，丢弃旧轮所有在途 speak_text+PCM（reply_end 不复位它，
  /// 专治「切走时旧轮未播完、切回后 core 补推旧轮 PCM 致窜台」）。仅新轮 reply_start 解除。
  bool _turnAborted = false;
  Timer? _reconnectTimer;
  bool _disposed = false;
  /// 设备正在说话（TTS 播放中）：供 UI 区分“正在说话”与“聆听中”。
  bool speaking = false;

  final _stateCtl = StreamController<IotDeviceClient>.broadcast();
  Stream<IotDeviceClient> get changes => _stateCtl.stream;
  void _notify() { if (_disposed) return; _stateCtl.add(this); }

  /// 发新消息时通知网关停掉上一轮还在合成的语音播报（不中止推理）。由界面注入 stopTts。
  Future<void> Function()? onAbortPrevTts;

  void _abortPrevTts() {
    final cb = onAbortPrevTts;
    final t0 = DateTime.now().millisecondsSinceEpoch;
    debugPrint('[SEQ] abortTts CALL t=$t0 gen=$_playGen turnAborted=$_turnAborted');
    if (cb == null) { debugPrint('[SEQ] abortTts NO-CB t=$t0'); return; }
    unawaited(() async {
      try {
        await cb();
        debugPrint('[SEQ] abortTts DONE t=${DateTime.now().millisecondsSinceEpoch} dt=${DateTime.now().millisecondsSinceEpoch - t0}ms');
      } catch (e) {
        debugPrint('[SEQ] abortTts ERR t=${DateTime.now().millisecondsSinceEpoch} err=$e');
      }
    }());
  }

  String get wsUrl => buildDeviceWsUrl(host: host, port: port, id: deviceId, token: token);

  // 重连退避：1/2/4/8/16/30s 封顶。
  static const _backoffs = [1, 2, 4, 8, 16, 30];
  int _retry = 0;
  bool authFailed = false; // 凭证无效（鉴权失败）= 停重试

  Future<void> connect() async {
    if (state == ConnState.online || state == ConnState.connecting) return;
    state = ConnState.connecting;
    _notify();
    try {
      debugPrint('[NETSW] ws connecting host=$host:$port id=$deviceId tokenSet=${token.isNotEmpty}');
      _ws = WebSocketChannel.connect(Uri.parse(wsUrl));
      await _ws!.ready.timeout(const Duration(seconds: 8));
      debugPrint('[NETSW] ws ready ok host=$host:$port');
      _ws!.sink.add(jsonEncode({
        't': 'hello',
        'caps': caps,
        'ip': '',
        'fw': 'mobile-1.0',
        'chip': 'mobile',
      }));
      state = ConnState.online;
      lastRxMs = DateTime.now().millisecondsSinceEpoch;
      _interrupted = false; // 新连接=新会话边界，复位打断态（reply_start 不再复位，防重连后残留 true 致静音）。
      _retry = 0;
      authFailed = false;
      _reconnectTimer?.cancel();
      _reconnectTimer = null;
      _notify();
      _sub = _ws!.stream.listen(_onFrame, onDone: _onClosed, onError: (_) => _onClosed());
      // 重连后补发当前静音态（网关默认非静音，不补会照推 PCM）。
      if (ttsMuted) _send({'t': 'mute', 'on': true});
      _startProbe();
      this._startCallMonitor();
      this._startPlayLoop();
      // 重连成功：若连续会话仍开启，恢复聆听
      if (continuous && sessionActive && !recording) {
        startTalk();
      }
    } catch (e) {
      debugPrint('[NETSW] ws connect FAIL host=$host:$port err=$e');
      state = ConnState.offline;
      _notify();
      _armReconnect();
    }
  }

  // 把一句 AI 文本并入聊天流：轮边界（用户起句后）或上一条不是文本时开新气泡，
  // 否则追加到最后一个文本气泡（一轮回复多句合并成一个气泡）。
  void _appendText(String text, {bool isUser = false}) {
    final last = chatItems.isNotEmpty ? chatItems.last : null;
    if (_newBubblePending || last == null || !last.isText || last.isUser != isUser) {
      debugPrint('[NEWBUBBLE] append-new user=$isUser pending=$_newBubblePending lastIsText=${last != null && last.isText} len=${chatItems.length}');
      chatItems.add(ChatItem.text(text, isUser: isUser)..tsMs = DateTime.now().millisecondsSinceEpoch);
      _newBubblePending = false;
    } else {
      last.text = last.text.isEmpty ? text : last.text + text;
    }
    if (chatItems.length > 60) chatItems.removeAt(0);
  }

  /// 一轮回复结束的唯一入口（reply_end 与 agent_status idle 都调它）：
  /// 复位打断态 + 清所有高亮 + 置 idle。幂等：已 idle 且无高亮时不重复 notify。
  // 只清高亮底色（不动 _interrupted/agentRunStatus）：语音播完兜底收尾用。
  void _clearHighlight() {
    bool had = false;
    for (final it in chatItems) {
      if (it.highlight != -1) {
        it.highlight = -1;
        had = true;
      }
    }
    if (had) _notify();
  }

  void _endTurn() {
    for (var i = chatItems.length - 6; i < chatItems.length; i++) {
      if (i < 0) continue;
      final it = chatItems[i];
      final t = it.text;
      debugPrint('[DUMP] #$i user=${it.isUser} seq=${it.seq} textLen=${t.length} sentCnt=${it.sentences.length} text=${t.length < 24 ? t : t.substring(0, 24)}');
    }
    _interrupted = false;
    final wasThinking = thinking;
    thinking = false; // 一轮结束思考必结束：连续会话 core 不推 think on=0 时防「思考中」残留。
    bool hadHighlight = false;
    for (final it in chatItems) {
      if (it.highlight != -1) {
        it.highlight = -1;
        hadHighlight = true;
      }
    }
    if (agentRunStatus != 'idle') {
      agentRunStatus = 'idle';
      _notify();
    } else if (hadHighlight || wasThinking) {
      _notify();
    }
  }

  /// 清空本地聊天流（新建会话/切员工时重置气泡）。
  void clearChat() {
    chatItems.clear();
    _pendingSubs.clear();
    _newBubblePending = false;
    _notify();
  }

    // 开启连续会话：麦克风常开，靠 VAD 起句发 talk_start、静音收束发 talk_end。
  // 采集拦门唯一：TTS 播放中（_playing）丢弃麦克风数据防回环；其余（含 thinking）皆可采集。
  Future<void> startTalk() async {
    if (state != ConnState.online || recording) return;
    sessionActive = true;
    if (!await _rec.hasPermission()) return;
    recording = true;
    _inUtterance = false;
    _silenceAccumMs = 0;
    _notify();
    Stream<Uint8List> stream;
    try {
      stream = await _rec.startStream(
        const RecordConfig(
          encoder: AudioEncoder.pcm16bits,
          numChannels: 1,
          sampleRate: 16000,
          autoGain: false,
          echoCancel: true,
          noiseSuppress: true,
          androidConfig: AndroidRecordConfig(audioSource: AndroidAudioSource.voiceCommunication),
        ),
      );
    } catch (_) {
      // 起流失败（常见：视频/其它 App 刚释放音频焦点未交还）：回滚 recording，不残留卡死态。
      recording = false;
      _recSub = null;
      _notify();
      return;
    }
    _recSub = stream.listen((chunk) {
      if (!recording || !sessionActive) return;
      if (_echoHoldActive) {
        // 段间空窗拖尾静默：刚播完一段、喇叭余音未散，这几百毫秒 chunk 全丢（不跑 VAD、不上行）。
        return;
      }
      if (_playing) {
        // TTS 播报中：仍跑 VAD 检测用户起句（真人声 rms 过阈→_vad 内 stopSpeaking 打断播报），
        // 但不把 chunk 上行（防喇叭里 AI 播报声被麦克风回采进 ASR）。起句后 _playing 转 false，
        // 后续 chunk 走正常路径上行。
        _vad(chunk);
        return;
      }
      if (_manualCapture) {
        // 单次说话（长按）：按住期间直接上行，不走 VAD 自动收束，松手才发 talk_end。
        if (_inUtterance) _ws?.sink.add(chunk);
        return;
      }
      _vad(chunk);
    }, onError: (_) => _onCaptureInterrupted(), onDone: () {
      // 采集流被系统中断（如视频/其它 App 抢走音频焦点）：标志与实际采集不一致会导致切回后无法连续对话。
      if (recording) _onCaptureInterrupted();
    });
  }

  /// 采集流被中断（视频页抢焦点等）：清 recording 与实际采集，若连续会话仍开则自动重开一次。
  void _onCaptureInterrupted() {
    if (_disposed) return;
    recording = false;
    _recSub = null;
    try { _rec.stop(); } catch (_) {}
    _notify();
    if (sessionActive && continuous && state == ConnState.online) {
      Future.delayed(const Duration(milliseconds: 300), () {
        if (sessionActive && continuous && !recording && state == ConnState.online) startTalk();
      });
    }
  }

  /// 恢复采集：视频/图片页返回后调用，彻底停掉可能被中断的旧 stream 再重开（连续会话仍开时）。
  /// 带重试：视频页 ExoPlayer 释放音频焦点是异步的，立即重开可能起流失败，隔段重试直到成功或超时。
  Future<void> resumeCapture() async {
    if (state != ConnState.online || !sessionActive || !continuous) return;
    recording = false;
    try { await _recSub?.cancel(); } catch (_) {}
    _recSub = null;
    try { await _rec.stop(); } catch (_) {}
    for (int i = 0; i < 6; i++) {
      await startTalk();
      if (recording) return;
      await Future.delayed(const Duration(milliseconds: 400));
    }
  }

  /// 手动起句（长按开始）：确保麦开 + 发 talk_start + 开手动采集。
  Future<void> beginManualTalk() async {
    if (state != ConnState.online) return;
    _manualOpenedSession = false;
    if (!recording) { _manualOpenedSession = true; await startTalk(); }
    if (!recording) return;
    _manualCapture = true;
    if (!_inUtterance) {
      _send({'t': 'talk_start', 'wake': '', 'sid': _subscribedSessionId});
      _inUtterance = true;
      _newBubblePending = true;
      _abortPrevTts();
      _resetForNewTurn();
      _notify();
    }
  }

  /// 手动收束（长按松手）：发 talk_end 发送该段。若本次长按新开了会话，发完停麦收 sessionActive 回待机。
  void endManualTalk() {
    _manualCapture = false;
    if (_inUtterance) {
      _inUtterance = false;
      _silenceAccumMs = 0;
      _send({'t': 'talk_end'});
    }
    if (_manualOpenedSession) {
      _manualOpenedSession = false;
      sessionActive = false;
      recording = false;
      _recSub?.cancel();
      _recSub = null;
      try { _rec.stop(); } catch (_) {}
    }
    _notify();
  }

  /// 手动取消（长按上滑后松手）：停麦、清本次录音，但**不发 talk_end**（丢弃本次段）。
  /// 收尾同 endManualTalk（若本次长按新开会话则停麦收 sessionActive 回待机），仅跳过 talk_end。
  /// 退出会话专用：若录音/连续会话活跃则停麦（不发 talk_end，避免切出动作本身触发新轮）。
  /// 切出后麦不再采集 → 不会 VAD 起句发 talk_start → 不会让 core 开新轮 abort 掉旧轮推理。
  void stopCapture() {
    if (!recording && !sessionActive) return;
    _inUtterance = false;
    _silenceAccumMs = 0;
    _manualCapture = false;
    _manualOpenedSession = false;
    sessionActive = false;
    recording = false;
    _recSub?.cancel();
    _recSub = null;
    try { _rec.stop(); } catch (_) {}
    _notify();
  }

  void cancelManualTalk() {
    _manualCapture = false;
    if (_inUtterance) {
      _inUtterance = false;
      _silenceAccumMs = 0;
    }
    if (_manualOpenedSession) {
      _manualOpenedSession = false;
      sessionActive = false;
      recording = false;
      _recSub?.cancel();
      _recSub = null;
      try { _rec.stop(); } catch (_) {}
    }
    _notify();
  }

  /// 本地 VAD 分段：静音→说话（rms 过阈）起句发 talk_start 并开始上行；
  /// 说话中连续静音超阈即收束发 talk_end。thinking 态不拦门，随时可起新句。
  void _vad(Uint8List chunk) {
    final rms = _rms(chunk);
    final chunkMs = (chunk.length ~/ 2) * 1000 ~/ 16000;
    final voiced = rms >= _vadStartRms;
    // 连续人声累计：过阈累加，不过阈清零。起句/播报中打断都要求累计达 _vadStartMs，
    // 滤掉单帧环境噪音尖峰（拍桌/碰麦/瞬时杂音）误判成说话。
    _voiceRunMs = voiced ? _voiceRunMs + chunkMs : 0;
    if (_voiceRunMs >= _vadStartMs) _lastVoiceActiveMs = DateTime.now().millisecondsSinceEpoch;
    if (!_inUtterance) {
      // 起句前：把音频攒进预缓冲（保留最近 _preRollMaxMs），起句时连同预缓冲上行，
      // 保住起句判定延迟（_vadStartMs）期间的开头一两个字。
      _preRoll.add(chunk);
      _preRollMs += chunkMs;
      while (_preRollMs > _preRollMaxMs && _preRoll.isNotEmpty) {
        _preRollMs -= (_preRoll.removeAt(0).length ~/ 2) * 1000 ~/ 16000;
      }
      if (_voiceRunMs >= _vadStartMs) {
        // 压缩中不监听语音输入：不起句、不上行（与 PC 同步，core 正在压缩上下文不能接新轮）。
        if (compacting) return;
        // 用户起句（连续人声达标）：若正在播报则立即打断（停当前段 + 作废旧段）。
        if (_playing || speaking) { debugPrint('[BARGE] vad-start while playing -> stopSpeaking'); unawaited(stopSpeaking()); }
        _send({'t': 'talk_start', 'wake': '', 'sid': _subscribedSessionId});
        _inUtterance = true;
        _newBubblePending = true;
        _abortPrevTts();
        _resetForNewTurn();
        _silenceAccumMs = 0;
        _notify();
        // 先上行预缓冲（含起句前开头语音），再上行当前 chunk。
        for (final c in _preRoll) { _ws?.sink.add(c); }
        _preRoll.clear();
        _preRollMs = 0;
        _ws?.sink.add(chunk);
        _uplinkActive = true;
        _uplinkSilentMs = 0;
      }
      return;
    }
    // 起句后上行能量门控（滞回+拖尾）：只把人声范围内的 chunk 上行给 ASR，低于门的背景杂音不上行。
    // rms>=_uplinkRms 上行并清静音累计；低于门累计超 _uplinkHangoverMs（覆盖词间自然停顿）即停上行。
    if (rms >= _uplinkRms) {
      _uplinkActive = true;
      _uplinkSilentMs = 0;
      _ws?.sink.add(chunk);
    } else {
      _uplinkSilentMs += chunkMs;
      if (_uplinkActive && _uplinkSilentMs <= _uplinkHangoverMs) {
        _ws?.sink.add(chunk); // 拖尾窗内仍上行（保词间停顿与尾音）
      } else {
        _uplinkActive = false; // 超拖尾：杂音不进 ASR
      }
    }
    // 用户正在说一句期间若网关 TTS 插进来播：连续人声达标即打断播报（盖过用户）。
    if (_voiceRunMs >= _vadStartMs && (_playing || speaking)) {
      debugPrint('[BARGE] user-speaking while playing -> stopSpeaking');
      unawaited(stopSpeaking());
    }
    // 收束判据用起句阈（rms<800 即算不再发声）：落在 600~800 的环境噪声/尾音不会无限续命，
    // 避免 _inUtterance 残留 true 导致 TTS 被 _waitNotSpeaking 拦死。
    if (voiced) {
      _silenceAccumMs = 0;
    } else {
      _silenceAccumMs += chunkMs;
      if (_silenceAccumMs >= _silenceMs) _endUtterance();
    }
  }

  // 收束当前一句：发 talk_end。
  void _endUtterance() {
    if (!_inUtterance) return;
    _inUtterance = false;
    _silenceAccumMs = 0;
    _uplinkActive = false;
    _uplinkSilentMs = 0;
    _send({'t': 'talk_end'});
    _notify();
  }

  /// 播放一条网关下行音频消息（wav/mp3/aac/ogg，走 flutter_sound fromDataBuffer）。
  /// 与 TTS/语音回放共用 _player，靠 _voicePlaying 串行。item 用于驱动气泡 play/pause 图标。
  Future<void> playAudio(ChatItem item) async {
    final bytes = item.audio;
    if (_disposed || bytes == null || bytes.isEmpty || _playing) return;
    final mime = item.audioMime;
    final codec = switch (mime) {
      'audio/mpeg' || 'audio/mp3' => Codec.mp3,
      'audio/aac' => Codec.aacADTS,
      'audio/ogg' => Codec.opusOGG,
      _ => Codec.pcm16WAV, // audio/wav 等带 header 的 WAV
    };
    _playing = true;
    _voicePlaying = true;
    voicePaused = false;
    item.playing = true; item.paused = false;
    _notify();
    final done = Completer<void>();
    try {
      await _player.openPlayer();
      await _player.startPlayer(
        codec: codec, fromDataBuffer: bytes,
        whenFinished: () { if (!done.isCompleted) done.complete(); },
      );
      // whenFinished 对 fromDataBuffer 播放不可靠触发（FlutterSound 9.x 已知坑），done.future 会卡到
      // 超时，期间 item.playing 恒 true 致播完后再点走暂停分支不重播。轮询 playerState 兜底：
      // 先进入 isPlaying，再回到 isStopped 即判播完（isPaused 不误判）。上限 ~120s 防卡死。
      var started = false;
      var ticks = 0;
      while (!done.isCompleted && ticks++ < 600) {
        await Future.delayed(const Duration(milliseconds: 200));
        final st = _player.playerState;
        if (st == PlayerState.isPlaying) {
          started = true;
        } else if (started && st == PlayerState.isStopped) {
          done.complete();
        }
      }
    } catch (_) {
      try { await _player.stopPlayer(); } catch (_) {}
    } finally {
      _playing = false;
      _voicePlaying = false;
      voicePaused = false;
      item.playing = false; item.paused = false;
      _notify();
    }
  }

  /// 点击语音气泡：正在播→暂停；已暂停→恢复；未在播→从头播。
  Future<void> toggleVoicePlayback(ChatItem item) async {
    if (item.playing) {
      if (item.paused) {
        try { await _player.resumePlayer(); } catch (_) {}
        item.paused = false; voicePaused = false;
      } else {
        try { await _player.pausePlayer(); } catch (_) {}
        item.paused = true; voicePaused = true;
      }
      _notify();
      return;
    }
    await playAudio(item);
  }

  int _rms(Uint8List pcm) {
    if (pcm.length < 2) return 0;
    int sum = 0;
    int n = 0;
    for (var i = 0; i + 1 < pcm.length; i += 2) {
      final s = pcm[i + 1] << 8 | pcm[i];
      final v = s > 32767 ? s - 65536 : s;
      sum += v * v;
      n++;
    }
    if (n == 0) return 0;
    return _isqrt(sum ~/ n);
  }

  int _isqrt(int x) {
    if (x <= 0) return 0;
    var r = x;
    var s = (x + 1) ~/ 2;
    while (s < r) {
      r = s;
      s = (r + x ~/ r) ~/ 2;
    }
    return r;
  }

  /// 回到会话：解除打断态恢复接收本轮后续播报（旧轮段已被 stopSpeaking 的 _playGen++ 作废）。
  void resumePlayback() {
    _interrupted = false;
  }

  /// 发新消息/起新一轮上行：彻底作废上一轮所有残留语音段（含停止后、发新消息前才到达的旧轮段），
  /// 再解除打断态恢复接收本轮播报。仅 _interrupted=false 不够：stopSpeaking 的 _playGen++ 只作废
  /// 当时已入队的段，网关后续推来的旧轮段用当前 gen，发新消息不复位 gen 就会被接着播。
  /// 切会话边界：压制旧会话在途播报（切走时未播、切回后 core 补推致窜台）。
  /// 仅新会话轮 reply_start 解除。与 stopSpeaking 区别：stopSpeaking 用 _interrupted（reply_end 会复位），
  /// 本压制用 _turnAborted（reply_end 不复位，跨切走/切回仍生效）。
  void suppressTurn() {
    _turnAborted = true;
    _interrupted = true;
    _playGen++;
    _sentenceQueue.clear();
    _segFlushTimer?.cancel();
    if (_curSeg.isNotEmpty) {
      try { _curSeg.clear(); } catch (_) {}
    }
  }

  void _resetForNewTurn() {
    _playGen++;
    debugPrint('[SEQ] RESET t=${DateTime.now().millisecondsSinceEpoch} newGen=$_playGen');
    _turnAborted = true; // 发新消息=新轮边界：压制旧轮一切在途 speak_text/PCM，直到新轮 reply_start 解除。
    _sentenceQueue.clear();
    _segFlushTimer?.cancel();
    if (_curSeg.isNotEmpty) {
      try { _curSeg.clear(); } catch (_) {}
    }
    _pendingSegs = 0;
    // 发新消息=新轮边界：立即停正在播的旧轮当前段（与语音起句 barge-in 一致）。
    // 旧轮后续未播段被 _turnAborted+gen 不匹配丢弃；新轮 reply_start 解除压制后播新回复。
    if (_playing || speaking) {
      _playing = false;
      speaking = false;
      try { unawaited(_player.stopPlayer()); } catch (_) {}
    }
    _interrupted = false;
  }

  /// 打断播报：立即停当前播放、丢弃已入队未播的段与待显字幕，并置 _interrupted
  /// 阻止后续段起播（直到下一轮 reply_start 复位）。不关麦、不退出会话。
  Future<void> stopSpeaking() async {
    _interrupted = true;
    _playGen++; // 作废已入队未播的旧 PCM 段：取出时 gen 不匹配即丢弃，防发新消息复位 _interrupted 后旧段泄漏播出。
    // 打断语音：清除当前高亮句 + 清空配对队列（后续语音不再播）。
    for (final it in chatItems) { if (it.highlight != -1) it.highlight = -1; }
    _sentenceQueue.clear();
    _segFlushTimer?.cancel();
    if (_curSeg.isNotEmpty) {
      try { _curSeg.clear(); } catch (_) {}
    }
    _pendingSubs.clear();
    _pendingSegs = 0;
    _playing = false;
    speaking = false;
    try { await _player.stopPlayer(); } catch (_) {}
    _notify();
  }

  /// 退出连续会话：停止麦克风 + 收束当前句 + 清思考态（用户主动停止出口）。
  Future<void> stopSession() async {
    sessionActive = false;
    thinking = false;
    _notify();
    if (_inUtterance) {
      _inUtterance = false;
      _silenceAccumMs = 0;
      _send({'t': 'talk_end'});
    }
    recording = false;
    try { await _recSub?.cancel(); } catch (_) {}
    _recSub = null;
    try { await _rec.stop(); } catch (_) {}
    _notify();
  }

  /// 拍照上行：非说话中发 JPEG 二进制帧，网关 save_frame 识别 JPEG 魔数后投会话（与 ESP32 同路）。
  // 返回 null=已上行；非 null=失败原因（供上层 toast 显示，免 logcat 定位）。
  Future<String?> sendImage(Uint8List jpeg) async {
    print('[sendImage] enter bytes=${jpeg.length} inUtterance=$_inUtterance state=$state');
    // 用户主动发的图：本地无条件先补一条右侧图片气泡（自己的操作反馈，不受采集/连状态影响）。
    chatItems.add(ChatItem.image(jpeg, isUser: true));
    if (chatItems.length > 60) chatItems.removeAt(0);
    _notify();
    if (_inUtterance) { print('[sendImage] UPSTREAM blocked by inUtterance'); return '正在播报中，请稍候再发'; }
    if (!await _ensureOnline()) { print('[sendImage] UPSTREAM ensureOnline failed'); return '连接未就绪，发送失败'; }
    try {
      _ws?.sink.add(jpeg);
      print('[sendImage] upstream ok, chatItems=${chatItems.length}');
      return null;
    } catch (e) {
      // state 卡 online 但 _ws.sink 已 closed（MIUI 选图重建 Activity 致 ws 半开死）：
      // 强制重连（绕过 connect 幂等）后重试一次发送。不重复补本地气泡。
      print('[sendImage] add failed (half-open ws): $e, force reconnect');
      if (!await _forceReconnectAndWait()) { print('[sendImage] force reconnect failed'); return '连接已断，重连失败，请重试'; }
      try {
        _ws?.sink.add(jpeg);
        print('[sendImage] upstream ok after reconnect');
        return null;
      } catch (e2) {
        print('[sendImage] add failed after reconnect: $e2');
        return '发送失败，请重试';
      }
    }
  }

  void _send(Map<String, dynamic> m) => _ws?.sink.add(jsonEncode(m));

  // 静音开关：设本地 ttsMuted + 通知网关（{"t":"mute","on":..}，on=true=静音=网关不合成/不推 PCM）。
  // 字幕不受影响；仅影响本设备。网关静音态下省流量+省算力。
  void setMuted(bool on) {
    ttsMuted = on;
    _send({'t': 'mute', 'on': on});
  }

  bool get online => state == ConnState.online;

  // 本地已显的发送文本队列（归一化 + 时间戳）：回推 user_text 按序消费匹配项判重。
  // 只记最后一条会在「连发多条」或「回推经 wake_inbox 排队延迟」时漏匹配→双气泡。
  final List<(String, int)> _sentQueue = [];
  static const int _sentDupWindowMs = 15000;

  // 文字上行：发 talk_text 帧 + 本地立即加右气泡。网关会回推 user_text，靠 _isDupSent 去重。
  // 回前台/切网后 ws 可能 offline/connecting/半开：先 _ensureOnline 等就绪，再发；
  // sink.add 抛异常（socket 已断）则 force reconnect 重发一次。与 sendImage 同口径。
  Future<void> sendText(String text) async {
    final t = text.trim();
    if (t.isEmpty) return;
    if (!await _ensureOnline()) return;
    try {
      _send({'t': 'talk_text', 'text': t, 'sid': _subscribedSessionId});
    } catch (_) {
      if (!await _forceReconnectAndWait()) return;
      try { _send({'t': 'talk_text', 'text': t, 'sid': _subscribedSessionId}); } catch (_) { return; }
    }
    // 用户主动发文字必独立成气泡：先置 pending 再 append，否则上一条也是 user 气泡时会被并进上一条。
    _newBubblePending = true;
    _appendText(t, isUser: true);
    _abortPrevTts();
    _resetForNewTurn();
    _sentQueue.add((_normText(t), DateTime.now().millisecondsSinceEpoch));
    if (_sentQueue.length > 20) _sentQueue.removeAt(0);
    _notify();
  }

  // 本地已显的发送文本，在队列里找归一化相同且未过窗的项则判重丢弃（避免双气泡）。
  bool _isDupSent(String text) {
    final now = DateTime.now().millisecondsSinceEpoch;
    _sentQueue.removeWhere((e) => now - e.$2 > _sentDupWindowMs);
    final n = _normText(text);
    if (n.isEmpty) return false;
    final idx = _sentQueue.indexWhere((e) => e.$1 == n);
    if (idx < 0) return false;
    _sentQueue.removeAt(idx);
    return true;
  }

  void _onClosed() {
    state = ConnState.offline;
    recording = false;
    _inUtterance = false;
    thinking = false;
    _notify();
    _armReconnect();
  }

  /// 自动重连：未主动关闭且已绑定设备时，按退避序列重试 connect（服务端重启后自动接回）。
  void _armReconnect() {
    if (_disposed || authFailed) return;
    final bound = deviceId.isNotEmpty && token.isNotEmpty;
    if (!bound || host.isEmpty) return; // 未绑定，不重连
    final s = _backoffs[_retry < _backoffs.length ? _retry : _backoffs.length - 1];
    _retry++;
    _reconnectTimer?.cancel();
    _reconnectTimer = Timer(Duration(seconds: s), () {
      if (!_disposed && state != ConnState.online) connect();
    });
  }

  Future<void> dispose() async {
    _disposed = true;
    _reconnectTimer?.cancel();
    _probeTimer?.cancel();
    _segFlushTimer?.cancel();
    _hlClearTimer?.cancel();
    await _callSub?.cancel();
    await _recSub?.cancel();
    await _sub?.cancel();
    // 后台切回前台时 ws 常半开（MIUI 挂起 socket，对端不发 close 帧），sink.close() 的 Future
    // 永不返回会卡死 dispose，致 _connect 死等、_connecting 恒 true、界面卡 connecting。
    // 加超时兜底：到点不再等旧 ws，让 _connect 继续建新连接（前面已留 600ms 让网关释放旧 id）。
    try {
      await _ws?.sink.close().timeout(const Duration(milliseconds: 800));
    } catch (_) {}
    try {
      await _rec.stop().timeout(const Duration(milliseconds: 800));
    } catch (_) {}
    try { await _player.stopPlayer().timeout(const Duration(milliseconds: 800)); } catch (_) {}
    try { await _player.closePlayer().timeout(const Duration(milliseconds: 800)); } catch (_) {}
    await _segCtl.close();
    await _stateCtl.close();
  }
}
