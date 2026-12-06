import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_sound/flutter_sound.dart';
import 'package:record/record.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

import 'agent_api.dart';
import 'chat_item.dart';
import 'ws_url.dart';

export 'chat_item.dart';

part 'iot_playback.dart';
part 'iot_history.dart';
part 'iot_reconnect.dart';
part 'iot_frames.dart';
part 'iot_group.dart';
part 'iot_upload.dart';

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
    this.caps = const ['volume', 'state', 'think', 'send_sms', 'dial', 'list_sms'],
    this.onAuthFail,
    List<ChatItem>? sharedChatItems,
  }) : chatItems = sharedChatItems ?? <ChatItem>[];

  final String host;
  final int port;
  final String deviceId;
  final String token;
  final List<String> caps;
  // 鉴权失败（凭证无效）时回调一次（UI 提示重新配对）。
  final void Function()? onAuthFail;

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
  /// 待显示字幕缓存：subtitle 帧到达先入此队，等对应 PCM 段 _playSegment 真正开播时才按序刷进 chatItems，
  /// 保证字幕与语音逐句同步（播哪句出哪句）。
  final List<String> _pendingSubs = [];
  /// 字幕→语音段配对队列：subtitle 到达时记录 (气泡, 句下标)，语音段开播时按序取出高亮该句。
  final List<(ChatItem, int)> _sentenceQueue = [];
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

  /// 连续对话：true = 静音自动收束 + 答完自动续听（对齐 ESP32）
  bool continuous = true;
  /// 连续会话是否开启（用户点麦克风开、再点关；关后不再采集）
  bool sessionActive = false;
  StreamSubscription<Uint8List>? _recSub;

  // VAD（本地静音收束）：PCM16 RMS 阈值与静音时长
  static const int _vadStartRms = 800;   // 高于此视为开始说话；收束判据也用此阈（rms<800 即算不再发声）
  static const int _silenceMs = 2000;    // 开始说话后连续静音 2s 即自动收束
  bool _inUtterance = false;             // 正在说一句（已发 talk_start）
  int _silenceAccumMs = 0;
  /// 最近一次语音活动（rms 过起句阈）的时间戳 ms：防句中停顿收束后 TTS 误插。
  int _lastVoiceActiveMs = 0;
  // 回声自录防护：TTS 播放期间（含尾帧后 1.5s）丢弃麦克风数据，不上传不参与 VAD。
  bool _playing = false;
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
  Timer? _reconnectTimer;
  bool _disposed = false;
  /// 设备正在说话（TTS 播放中）：供 UI 区分“正在说话”与“聆听中”。
  bool speaking = false;

  final _stateCtl = StreamController<IotDeviceClient>.broadcast();
  Stream<IotDeviceClient> get changes => _stateCtl.stream;
  void _notify() { if (_disposed) return; _stateCtl.add(this); }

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
      chatItems.add(ChatItem.text(text, isUser: isUser));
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

  Future<void> _handleCmd(Map<String, dynamic> v) async {
    final id = v['id'] as String? ?? '';
    final op = v['op'] as String? ?? '';
    final args = (v['args'] as Map?)?.cast<String, dynamic>() ?? {};
    bool ok = true;
    dynamic detail;
    switch (op) {
      case 'think':
        final on = (args['on'] as num?)?.toInt() == 1;
        thinking = on;
        // 气泡边界由 reply_start（core 在 message_start 推）唯一负责。think on=1 不再置 _newBubblePending：
        // 一轮内 core 会多次推 think on=1（工具轮/续写边界），重复置位会让后续 speak_text 再建一个气泡 = 重复。
        // 思考中不拦门采集：麦克风常开 + VAD 分段，用户在 thinking 态说话也能上行新语音段。
        _notify();
        break;
      case 'volume':
        volume = (args['level'] as num?)?.toInt() ?? volume;
        _notify();
        break;
      case 'state':
        detail = {'caps': caps, 'volume': volume, 'thinking': thinking};
        break;
      case 'compacting':
        // core 推该设备绑定 agent 会话是否在压缩上下文（on=true 禁上行，false 恢复）。
        final on = (v['on'] as bool?) ?? false;
        if (compacting != on) { compacting = on; _notify(); }
        break;
        case 'exit':
        _endUtterance();
        break;
      case 'send_sms': {
        final number = (args['number'] as String?)?.trim() ?? '';
        final body = (args['body'] as String?) ?? '';
        if (number.isEmpty) {
          ok = false; detail = 'empty number';
        } else {
          final sp = await SharedPreferences.getInstance();
          final subId = sp.getInt('ckmob_sim_sub_id') ?? -1;
          try {
            final ch = const MethodChannel('com.cockpit/cockpit/sim');
            await ch.invokeMethod('smsWithSim', {'number': number, 'body': body, 'subId': subId});
            detail = 'sent';
          } catch (e) {
            ok = false; detail = 'sms_failed: $e';
          }
        }
        break;
      }
      case 'dial': {
        final number = (args['number'] as String?)?.trim() ?? '';
        if (number.isEmpty) {
          ok = false; detail = 'empty number';
        } else {
          final sp = await SharedPreferences.getInstance();
          final subId = sp.getInt('ckmob_sim_sub_id') ?? -1;
          try {
            final ch = const MethodChannel('com.cockpit/cockpit/sim');
            await ch.invokeMethod('dialWithSim', {'number': number, 'subId': subId});
            detail = 'dialed';
          } catch (e) {
            ok = false; detail = 'dial_failed: $e';
          }
        }
        break;
      }
      case 'list_sms': {
        final unreadOnly = (args['unreadOnly'] as bool?) ?? false;
        final limit = (args['limit'] as num?)?.toInt() ?? 30;
        try {
          final ch = const MethodChannel('com.cockpit/cockpit/sim');
          final res = await ch.invokeMethod<List<dynamic>>('listSms', {'unreadOnly': unreadOnly, 'limit': limit});
          detail = res ?? const [];
        } catch (e) {
          ok = false; detail = 'list_sms_failed: $e';
        }
        break;
      }
      default:
        ok = false;
        detail = 'unsupported op $op';
    }
    _send({'t': 'ack', 'id': id, 'ok': ok, 'detail': detail});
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
      if (_playing) return; // TTS 播放中：丢弃麦克风数据，防回声自录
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
      _send({'t': 'talk_start', 'wake': ''});
      _inUtterance = true;
      _newBubblePending = true;
      _interrupted = false; // 用户主动起新一轮上行：解除上一轮打断态，恢复接收播报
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
    if (rms >= _vadStartRms) _lastVoiceActiveMs = DateTime.now().millisecondsSinceEpoch;
    if (!_inUtterance) {
      if (rms >= _vadStartRms) {
        _send({'t': 'talk_start', 'wake': ''});
        _inUtterance = true;
        _newBubblePending = true;
        _interrupted = false; // 用户主动起新一轮上行：解除上一轮打断态，恢复接收播报
        _silenceAccumMs = 0;
        _notify();
        _ws?.sink.add(chunk);
      }
      return;
    }
    _ws?.sink.add(chunk);
    // 收束判据用起句阈（rms<800 即算不再发声）：落在 600~800 的环境噪声/尾音不会无限续命，
    // 避免 _inUtterance 残留 true 导致 TTS 被 _waitNotSpeaking 拦死。
    if (rms >= _vadStartRms) {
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

  String? _lastSentText;
  int _lastSentAtMs = 0;

  // 文字上行：发 talk_text 帧 + 本地立即加右气泡。网关会回推 user_text，靠 _isDupSent 去重。
  void sendText(String text) {
    final t = text.trim();
    if (t.isEmpty) return;
    _send({'t': 'talk_text', 'text': t});
    _appendText(t, isUser: true);
    _newBubblePending = true;
    _interrupted = false; // 用户主动发新一轮：解除上一轮打断态，恢复接收播报
    _lastSentText = t;
    _lastSentAtMs = DateTime.now().millisecondsSinceEpoch;
    _notify();
  }

  // 本地已显的发送文本，在 3s 窗口内与回推 user_text 归一化相同则判重丢弃（避免双气泡）。
  bool _isDupSent(String text) {
    final last = _lastSentText;
    if (last == null) return false;
    if (DateTime.now().millisecondsSinceEpoch - _lastSentAtMs > 3000) {
      _lastSentText = null;
      return false;
    }
    if (text.replaceAll(RegExp(r'\s+'), '') == last.replaceAll(RegExp(r'\s+'), '')) {
      _lastSentText = null;
      return true;
    }
    return false;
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
