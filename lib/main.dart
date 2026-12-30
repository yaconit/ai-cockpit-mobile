import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import 'file_open.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'agent_picker.dart';
import 'home_shell.dart';
import 'scan_page.dart';
import 'video_player_page.dart';

import 'agent_api.dart';
import 'site_auth.dart';
import 'conn_diag.dart';
import 'chat_input.dart';
import 'top_toast.dart';
import 'agent_status.dart';
import 'iot_device_client.dart';
import 'tunnel_session.dart';
import 'tunnel_pair_page.dart';
import 'device_bubbles.dart';
import 'chat_area.dart';
import 'image_editor_page.dart';
import 'theme_colors.dart';
import 'notif_service.dart';
import 'voice_ptt.dart';
import 'theme_mode.dart';
import 'gateway_profiles.dart';

part 'main_menu.dart';
part 'main_pair.dart';
part 'main_photo.dart';
part 'main_status.dart';
part 'main_view.dart';

void main() {
  initThemeMode();
  runApp(const CockpitMobileApp());
}

// 全局 ScaffoldMessenger：项目页 pop 关闭后仍能弹底部提示（切换成功/失败）。
final GlobalKey<ScaffoldMessengerState> rootScaffoldMessengerKey = GlobalKey<ScaffoldMessengerState>();

class CockpitMobileApp extends StatelessWidget {
  const CockpitMobileApp({super.key});
  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<ThemeMode>(
      valueListenable: themeModeNotifier,
      builder: (_, mode, __) => MaterialApp(
        title: 'AI驾驶舱 移动端',
        debugShowCheckedModeBanner: false,
        scaffoldMessengerKey: rootScaffoldMessengerKey,
        themeMode: mode,
        theme: ThemeData(
          colorScheme: ColorScheme.fromSeed(seedColor: kSeed),
          useMaterial3: true,
        ),
        darkTheme: ThemeData(
          colorScheme: ColorScheme.fromSeed(seedColor: kSeed, brightness: Brightness.dark),
          useMaterial3: true,
        ),
        home: const HomeShell(),
      ),
    );
  }
}

class DevicePage extends StatefulWidget {
  const DevicePage({super.key, this.fromList = false, this.onBack, this.onAgentsChanged, this.onProjectSwitch, this.onSessionsChanged, this.onConnected});
  // fromList=true：从员工列表进入。连接引导页（扫码配网）只在 App 启动时弹，
  // 这里连不上只显示连接状态 + 返回，不再弹扫码引导。
  final bool fromList;
  // onBack：fromList 时顶部返回按钮回调（壳层隐藏聊天页）。
  final VoidCallback? onBack;
  // onAgentsChanged/onProjectSwitch：收到 ws 广播帧时通知壳层刷新列表/会话。
  final VoidCallback? onAgentsChanged;
  final VoidCallback? onProjectSwitch;
  // onSessionsChanged：新建会话后主动通知壳层刷新会话列表（否则列表缓存旧 sessionId，
  // 退出再点进来带旧 id 又拉旧历史）。
  final VoidCallback? onSessionsChanged;
  // onConnected：隧道/连接就绪后通知壳层刷新会话列表（会话页 initState 太早会误报「尚未配网」）。
  final VoidCallback? onConnected;
  @override
  State<DevicePage> createState() => DevicePageState();
}

class DevicePageState extends State<DevicePage>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  static const _cfgHost = String.fromEnvironment('IOT_HOST');
  static const _cfgPort = String.fromEnvironment('IOT_PORT');
  static const _cfgId = String.fromEnvironment('IOT_ID');
  static const _cfgToken = String.fromEnvironment('IOT_TOKEN');
  static const _autoConnect = bool.fromEnvironment('IOT_AUTOCONNECT');

  final _host = TextEditingController();
  final _port = TextEditingController(text: '31003');
  final _id = TextEditingController();
  final _token = TextEditingController();
  final _text = TextEditingController();
  final _inputKey = GlobalKey<ChatInputBarState>();
  final GlobalKey _moreBtnKey = GlobalKey();
  IotDeviceClient? _client;
  // 会话气泡跨 client 重建共享（main 持有，注入给每个 client）：重连/去抖 skip 都不丢本地气泡。
  final List<ChatItem> _chatItems = <ChatItem>[];
  StreamSubscription? _sub;
  // 网络切换（WiFi↔蜂窝）监听：tsnet/magicsock 切网后不自愈，需强制重连。
  NetworkWatcher? _watcher;
  ConnState _state = ConnState.idle;
  bool _thinking = false;
  bool _compacting = false;
  bool _recording = false;
  bool _sessionActive = false;
  bool _speaking = false;
  static const _fabCh = MethodChannel('com.cockpit/cockpit/fab');
  static const _fabEv = EventChannel('com.cockpit/cockpit/fab_events');
  StreamSubscription<dynamic>? _fabSub;
  late final AnimationController _pulse;
  // 前台/后台跟踪：后台时 AI 一轮完成走系统通知。
  bool _foreground = true;
  bool _fabOn = false; // 悬浮球是否开启：开着时即使 App 在后台也照常语音播报。
  String _lastRunStatus = '';

  // 内置 P2P 组网（tsnet）：用户自填 controlUrl/authKey（Keystore），按网关地址 ip:port 入网 + 本地回环转发。
  TunnelSession? _session;
  bool _hasPaired = false; // 曾配过网（host+token 或自配隧道 controlUrl），连不上时引导页走「重试」而非「扫码」
  bool _tunnelReady = false; // 已配置自配隧道 controlUrl（外网隧道可用）；false=仅局域网
  bool _ttsMuted = false; // 聊天页局部 TTS 静音（进/切聊天页时按 _globalMuted 初始化，聊天页里改只影响本页）
  bool _globalMuted = false; // 全局默认 TTS 静音（设置页读写，持久化到 SharedPreferences）
  // 会话是否激活（App 前台 + 正停留在该会话页）。仅激活时才允许语音播报；
  // 未激活/退后台时发 mute on 让网关不合成不推 PCM（省流量，后台会话不播）。
  bool _chatActive = false;
  // 本次连接实际使用的 host/port（P2P 就绪时改写为 127.0.0.1:<forwardPort>）。
  String _liveHost = '';
  int _livePort = 0;

  // 绑定对话员工（卡片展示 + 点击切换）
  AgentInfo? _agent;
  List<AgentInfo> _agents = const [];
  AgentApi? _api;
  // 连接链路诊断日志（供未连接页浮层显示，主公截图定位用）。
  final ConnLog _connLog = ConnLog();
  void _log(String s) {
    _connLog.add(s);
    if (mounted) setState(() {});
  }

  // 设备网关 REST（与 /device/ws 同 host:port，鉴权走 query id/token）

  @override
  void initState() {
    super.initState();
    debugPrint('[BUILD] v-table-fix-20261208-2042');
    WidgetsBinding.instance.addObserver(this);
    _text.addListener(() { if (mounted) setState(() {}); });
    _pulse = AnimationController(vsync: this, duration: const Duration(milliseconds: 1100))..repeat();
    if (_cfgHost.isNotEmpty) _host.text = _cfgHost;
    if (_cfgPort.isNotEmpty) _port.text = _cfgPort;
    if (_cfgId.isNotEmpty) _id.text = _cfgId;
    if (_cfgToken.isNotEmpty) _token.text = _cfgToken;
    _watcher = NetworkWatcher(onReconnect: _netReconnect)..start();
    NotifService.instance.init();
    _fabSub = _fabEv.receiveBroadcastStream().listen((e) {
      if (e == 'tap' && mounted) _toggleTalk();
    });
    // 顶部运行态由 ws agent_status 帧驱动（core 状态变化时推）；重连回灌由 _loadAgent 覆盖。不再轮询。
    _load();
  }

  // 网络切换后重连：拆掉旧隧道再起（_connect 会走 _p2pForward 重新评估 LAN/隧道）。
  Future<void> _netReconnect() async {
    if (!mounted) return;
    if (_client == null) return; // 未连过：无需重连
    final p = _session?.p2p;
    debugPrint('[NETSW] reconnect before: isUp=${p?.isUp} target=${p?.target} liveHost=$_liveHost:$_livePort');
    _log('network reconnect: p2p.stop + _connect');
    final t0 = DateTime.now().millisecondsSinceEpoch;
    try {
      await _session?.p2p.stop();
    } catch (_) {}
    debugPrint('[NETSW] p2p.stop done +${DateTime.now().millisecondsSinceEpoch - t0}ms');
    await _connect();
    debugPrint('[NETSW] reconnect after _connect: liveHost=$_liveHost:$_livePort +${DateTime.now().millisecondsSinceEpoch - t0}ms');
  }

  Future<void> _load() async {
    final sp = await SharedPreferences.getInstance();
    if (_cfgHost.isEmpty) _host.text = sp.getString('host') ?? '';
    if (_cfgPort.isEmpty) _port.text = sp.getString('port') ?? '31003';
    if (_cfgId.isEmpty) _id.text = sp.getString('id') ?? '';
    if (_cfgToken.isEmpty) _token.text = sp.getString('token') ?? '';
    _globalMuted = sp.getBool('tts_muted') ?? false;
    _ttsMuted = _globalMuted;
    // 先按 SharedPreferences（LAN host/token）算 _hasPaired，不依赖 Keystore。
    _hasPaired = _host.text.isNotEmpty && _token.text.isNotEmpty;
    final s = _session ??= TunnelSession();
    // 自配隧道就绪：Keystore 里有 controlUrl（扫码预填下发）。Keystore 读加 try-catch（强杀后首次读/密钥失效可能抛）。
    try {
      final (ctl, _) = await s.auth.selfHostCreds();
      _tunnelReady = ctl.isNotEmpty;
      if (_tunnelReady) _hasPaired = true;
    } catch (e) {
      _log('load selfHostCreds FAIL $e');
    }
    _log('load host=${_host.text} token=${_token.text.isNotEmpty ? "set" : "empty"} paired=$_hasPaired tunnelReady=$_tunnelReady');
    // 防丢：若档案库为空但当前已配好网关，把当前生效凭证快照补录进库，已有网关不丢且立即可切换。
    if (_hasPaired) {
      try {
        final gp = GatewayProfiles();
        if ((await gp.load()).isEmpty) {
          final prof = await captureActiveProfile();
          if (prof.deviceId.isNotEmpty || prof.host.isNotEmpty) {
            await gp.upsert(prof);
            _log('seed current gateway into profile store key=${prof.key}');
          }
        }
      } catch (e) {
        _log('seed gateway profile FAIL $e');
      }
    }
    // 凭证已读完，_hasPaired/_tunnelReady 已定，退出加载态（首帧不再按初始 false 闪「未绑定」）。
    if (mounted) setState(() => _loading = false);
    if (_autoConnect) {
      if (_hasPaired && mounted) setState(() => _state = ConnState.connecting);
      await Future.delayed(const Duration(milliseconds: 800));
      await _connect();
    } else if (_hasPaired) {
      // 已绑定过（LAN 配网 host/token 或自配隧道 controlUrl）：自动重连。
      _log('auto-reconnect triggered');
      await _connect();
    } else {
      _log('no trigger condition met, show disconnected guide');
    }
  }

  Future<void> _save() async {
    final sp = await SharedPreferences.getInstance();
    await sp.setString('host', _host.text.trim());
    await sp.setString('port', _port.text.trim());
    await sp.setString('id', _id.text.trim());
    await sp.setString('token', _token.text.trim());
  }

  // 打开隧道管理页（只读状态 + 连接）。
  Future<void> _openTunnel() async {
    final s = _session ??= TunnelSession();
    await Navigator.of(context).push<Map<String, dynamic>>(
      MaterialPageRoute(
        builder: (_) => TunnelPairPage(
          session: s,
          // 点连接：强制走隧道（跳过 LAN 优先探测），连完返回隧道页刷新状态，不退出。
          onConnect: () async {
            _forceTunnel = true;
            try {
              await _connect();
            } finally {
              _forceTunnel = false;
            }
          },
        ),
      ),
    );
  }

  // 隧道页手动连接时置 true：_p2pForward 跳过 LAN 直连探测，强制起隧道。
  bool _forceTunnel = false;

  bool _connecting = false;
  // 首帧加载态：_load（异步读 sp+Keystore）未跑完前 _hasPaired/_state 未定，不能按初始值渲染引导页。
  bool _loading = true;
  Future<void> _connect() async {
    if (_connecting) {
      _log('connect skipped: already connecting');
      // 去抖 skip：已有 _connect 在途。_client 可能已连上（或即将连上），主动同步 _state 兜底，
      // 防 resumed 回前台被 skip 后界面卡 connecting。仅在已 online 时切走 connecting（否则保持 connecting）。
      if (mounted && _client?.state == ConnState.online) setState(() => _state = ConnState.online);
      return;
    }
    _connecting = true;
    // 连接建立中（_connect 在途）立即置 connecting，避免 _save/权限/p2pForward 等 await 期间
    // _state 停 idle 致引导页 paired=true 提前渲染「连接失败」误导。
    if (mounted) setState(() => _state = ConnState.connecting);
    try {
    _log('connect enter');
    await _save();
    final micDenied = await Permission.microphone.request().isDenied;
    _log('connect micDenied=$micDenied');
    if (micDenied) {
      if (mounted) _snack('需要麦克风权限');
      return;
    }
    await _client?.dispose();
    // 旧 client ws 已 sink.close，但网关 hub 释放该 deviceId 需时间（尤其 10054 OS 断时检测滞后）。
    // 立即用同 deviceId 建新连接会触发网关同 id 重复 attach 互踢（旧收 Close、新又被踢循环）。
    // 留窗口让网关侧彻底释放旧连接再建新的。
    await Future.delayed(const Duration(milliseconds: 600));
    final reqHost = _host.text.trim();
    final reqPort = int.tryParse(_port.text.trim()) ?? 31003;
    final fwd = await _p2pForward(reqHost, reqPort);
    _log('p2pForward result=$fwd');
    debugPrint('[NETSW] _connect fwd=$fwd reqHost=$reqHost:$reqPort');
    _liveHost = fwd?.$1 ?? reqHost;
    _livePort = fwd?.$2 ?? reqPort;
    // 连接地址已切到新网关：刷新缓存的 api（_api），否则 publicApiLive() 仍返回旧连接、
    // 会话列表刷新读到上一台网关数据（切换慢一拍）。必须在 onConnected 之前置。
    _api = _mkApi();
    // 隧道/连接就绪：通知壳层刷新会话列表。会话页 initState 太早（隧道未连上）会误报「尚未配网」，
    // 连上后必须主动刷一次，否则停在误报页不自动恢复。
    widget.onConnected?.call();
    // ws/HTTP 鉴权统一走网关本地 id+token（配网码下发，存 Keystore），与局域网直连同一套。
    _log('connect host=$_liveHost:$_livePort id=${_id.text.trim()} tokenSet=${_token.text.isNotEmpty}');
    final c = IotDeviceClient(
      host: _liveHost,
      port: _livePort,
      deviceId: _id.text.trim(),
      token: _token.text.trim(),
      onAuthFail: () => _snack('网关凭证无效，需重新扫码配对'),
      onAgentsChanged: () => widget.onAgentsChanged?.call(),
      onProjectSwitch: () => widget.onProjectSwitch?.call(),
      sharedChatItems: _chatItems,
    );
    _sub = c.changes.listen((cli) {
      if (!mounted) return;
      setState(() {
        // 隧道握手期间 ws 会多次重试失败、client.state 在 connecting↔offline 抖动，
        // 若直接落 offline 会闪「已绑定，连接失败」误导。_connect 在途时保持 connecting。
        _state = (_connecting && cli.state == ConnState.offline) ? ConnState.connecting : cli.state;
        _thinking = cli.thinking;
        // 压缩结束（compacting true→false）：core 压缩会重写 JSONL、行号从 0 重排，本地缓存的旧行号水位作废，
        // 下次切进来按旧水位增量拉会拉不到新数据。清缓存强制下次走全量重拉。
        if (_compacting && !cli.compacting) _histCache.clear();
        _compacting = cli.compacting;
        _recording = cli.recording;
        _sessionActive = cli.sessionActive;
        _speaking = cli.speaking;
        // 随 ws 回复边界推送实时刷新顶部卡片运行态（与列表同源）。
        final a = _agent;
        if (a != null && a.status != cli.agentRunStatus) {
          _agent = a.copyWith(status: cli.agentRunStatus);
        }
      });
      // 隧道场景 _connect 里 _loadAgent 跑时 tsnet 转发端口未就绪，currentAgent HTTP 被拒、
      // _agent 留 null（顶部「未选择员工」、消息列表空）。ws 真正 online 后补拉一次。
      if (cli.state == ConnState.online && _agent == null && !_agentLoading) {
        _loadAgent(forceHistory: true);
      }
      _pushFabPhase();
      // 一轮完成（running→idle）且 App 在后台：发系统通知提醒主公。
      final run = cli.agentRunStatus.trim().toLowerCase();
      debugPrint('[NOTIF] run=$run last=$_lastRunStatus fg=$_foreground');
      if (_lastRunStatus == 'running' && run == 'idle' && !_foreground) {
        final name = _agent?.name ?? 'AI 员工';
        NotifService.instance.showDone('$name 已完成', '回复已生成，点击查看', agentId: _agent?.id ?? '', sessionId: _openSessionId, sessionKey: _subKey, project: _curProject);
      }
      _lastRunStatus = run;
    });
    _client = c;
    c.onAbortPrevTts = () async {
      final api = _api ?? _mkApi();
      if (api.configured) await api.stopTts();
    };
    c.ttsMuted = _ttsMuted;
    _applyMute();
    // chatItems 是 main 持有的共享引用，重建不丢。loadHistory 已改合并(不 clear)，
    // 重连总是拉服务端历史补新增 + 保留本地未落库气泡。
    await c.connect();
    _loadAgent(forceHistory: true);
    } finally {
      _connecting = false;
      // 主动同步 _state：发图/选图触发的重连可能走 client 内部路径连上，changes 流时序不可靠，
      // _connect 完成后读 _client 真实 state 兜底，防界面卡 connecting。
      if (mounted) setState(() => _state = _client?.state ?? _state);
    }
  }

  AgentApi _mkApi() => AgentApi(
        host: _liveHost.isNotEmpty ? _liveHost : _host.text.trim(),
        port: _livePort != 0 ? _livePort : (int.tryParse(_port.text.trim()) ?? 31003),
        deviceId: _id.text.trim(), token: _token.text.trim(),
      );

  // 拉取当前绑定员工（失败静默：网关未重启/未绑时卡片回退显示设备信息）
  bool _agentLoading = false;
  bool _historyLoading = false;
  Future<void> _loadAgent({bool forceHistory = false, bool replace = false}) async {
    if (_agentLoading) return;
    _agentLoading = true;
    try {
    final api = _mkApi();
    _api = api;
    debugPrint('[AGENT] loadAgent configured=${api.configured} id=${api.deviceId} host=${api.host}:${api.port}');
    if (!api.configured) return;
    try {
      final a = await api.currentAgent();
      debugPrint('[AGENT] currentAgent -> ${a == null ? 'NULL' : 'id=${a.id} name=${a.name} status=${a.status}'}');
      // 重连后回灌真实运行态：core agent_status 只在状态变化时推一次，员工已在跑时重连收不到新帧，
      // agentRunStatus 会停在 idle。这里用 currentAgent 返回的实时 status 对齐，避免顶部监听器覆盖回 idle。
      if (a != null && (a.status == 'running' || a.status == 'idle')) {
        _client?.agentRunStatus = a.status;
      }
      if (mounted) setState(() => _agent = a);
      _applyOutputRate(a);
      if (a != null) await _loadHistory(api, force: forceHistory, replace: replace, sessionId: _openSessionId);
      // 重连后 core 端 cur_session 随新连接重置，重新上报当前会话 key（非主会话不丢订阅）。
      if (_subKey.isNotEmpty) _client?.subscribeSession(_subKey, sessionId: _openSessionId);
    } catch (e) {
      debugPrint('[AGENT] currentAgent THROW $e');
    }
    } finally {
      _agentLoading = false;
    }
  }

  // 拉取当前员工主会话历史并灌进气泡（切员工/重连后恢复上下文）。
  Future<void> _loadHistory(AgentApi api, {bool force = false, bool replace = false, String sessionId = ''}) async {
    // 缓存 key：非主会话用 sessionId（全局唯一，跨项目不撞）；主会话用 agent:<id> + 项目名。
    // 主会话 sessionId 常为空，仅用 agent:<id> 会在「全部项目」下跨项目撞 key（同一员工不同项目是不同会话）
    // → 切到另一项目的同一员工秒开命中上个项目会话缓存 = 串会话。加项目名隔离。
    final cacheKey = sessionId.isNotEmpty ? sessionId : 'agent:${_agent?.id ?? _openAgentId}|$_curProject';
    // 发起时快照当前打开的会话：异步 fetch 返回后若已切走（_openSessionId/_openAgentId 变了），
    // 丢弃不落地，防旧会话历史写进新会话（串会话竞态）。
    final reqSid = _openSessionId;
    final reqAgent = _openAgentId;
    bool stillCurrent() => _openSessionId == reqSid && _openAgentId == reqAgent;
    // replace=true（切员工/切项目）：先清空旧员工气泡（消除窜台），空窗期显「加载中…」占位（消除空白闪烁）。
    if (replace) {
      final cached = _histCache[cacheKey];
      if (cached != null && cached.isNotEmpty) {
        // 命中本地缓存：先用缓存秒开（不显加载中），再后台增量拉 seq>maxSeq 的新增。
        _client?.loadHistory(cached, replace: true);
        if (mounted) setState(() {});
        final maxSeq = cached.map((r) => (r['seq'] as num?)?.toInt() ?? -1).reduce((a, b) => a > b ? a : b);
        try {
          final inc = sessionId.isNotEmpty
              ? await api.sessionHistory(sessionId, since: maxSeq)
              : await api.history(since: maxSeq);
          if (!stillCurrent()) return;
          if (inc.isNotEmpty) {
            final merged = [...cached, ...inc];
            _histCache[cacheKey] = merged;
            _client?.loadHistory(merged, force: true);
          }
        } catch (_) {}
        _historyLoading = false;
        if (mounted) setState(() {});
        return;
      }
      _historyLoading = true;
      _client?.clearChat();
      if (mounted) setState(() {});
    }
    try {
      // sessionId 非空=非主会话（心跳/任务/定时）：按 sid 拉历史；否则拉当前绑定员工主会话。
      // 失败重试一次：瞬时网络/网关抖动时静默吞错会导致「回前台/切会话不拉新消息」，补一次。
      List<Map<String, dynamic>> rows;
      try {
        rows = sessionId.isNotEmpty ? await api.sessionHistory(sessionId) : await api.history();
      } catch (_) {
        await Future.delayed(const Duration(milliseconds: 600));
        rows = sessionId.isNotEmpty ? await api.sessionHistory(sessionId) : await api.history();
      }
      if (!stillCurrent()) return;
      _histCache[cacheKey] = rows;
      _client?.loadHistory(rows, force: force, replace: replace);
    } catch (_) {}
    _historyLoading = false;
    if (mounted) setState(() {});
  }

  // 打断播报：停本地播放 + 通知网关只停本轮语音（stop_tts，不中止推理，会话与字幕继续）。
  Future<void> _stopSpeaking() async {
    await _client?.stopSpeaking();
    final api = _api ?? _mkApi();
    if (api.configured) {
      try { await api.stopTts(); } catch (_) {}
    }
    if (mounted) setState(() {});
  }

  // 新建会话：轮转当前员工主会话（旧会话转历史），本地清空气泡。
  Future<void> _newSession() async {
    final api = _api ?? _mkApi();
    if (!api.configured) {
      _snack('未配置网关，无法新建会话');
      return;
    }
    try {
      final newId = await api.newSession();
      // 轮转后主会话 id 变了（key 不变）：把订阅/拉历史的 sessionId 切到新 id，
      // 否则切进来按旧 id 又拉回旧历史（“新建后旧消息还在”）。
      if (newId.isNotEmpty) {
        _openSessionId = newId;
        _subSessionId = newId;
        final key = _subKey.isNotEmpty ? _subKey : 'agent:${_openAgentId}:main';
        _subKey = key;
        _client?.subscribeSession(key, sessionId: newId);
      }
      _client?.clearChat();
      if (mounted) setState(() {});
      // 主动通知壳层刷新会话列表：列表里该员工会话行要换成新 sessionId，
      // 否则退出再点进来带旧 id 又拉旧历史。
      widget.onSessionsChanged?.call();
      _snack('已新建会话');
    } catch (e) {
      _snack('新建会话失败: $e');
    }
  }

  // 把 /device/agent 返回的 outputRate 推入播放器（0 不覆盖，保留上次值）。
  void _applyOutputRate(AgentInfo? a) {
    if (a != null && a.outputRate > 0) _client?.outputRate = a.outputRate;
  }

  // 点击卡片：拉员工列表并弹出选择器，选中后改绑
  Future<void> _pickAgent() async {
    final api = _mkApi();
    if (!api.configured) {
      _snack('未配置网关，无法切换员工');
      return;
    }
    // 打开即重拉，避免用旧快照（ws 推送与列表快照竞态）。
    try {
      final list = await api.listAgents();
      if (mounted) setState(() => _agents = list);
    } catch (e) {
      _snack('员工列表获取失败: $e');
      return;
    }
    if (!mounted) return;
    if (_agents.isEmpty) {
      _snack('暂无可选员工');
      return;
    }
    // 当前绑定项 status 用顶部 _agent.status 覆盖（同源），避免 ws 推送与列表快照不一致。
    final cur = _agent;
    final display = cur == null
        ? _agents
        : _agents
            .map((a) => a.id == cur.id ? a.copyWith(status: cur.status) : a)
            .toList();
    final picked = await showModalBottomSheet<AgentInfo>(
      context: context,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      isScrollControlled: true,
      builder: (ctx) => AgentPicker(agents: display, currentId: _agent?.id, seed: kSeed, avatarBuilder: _agentAvatar),
    );
    if (picked == null || picked.id == _agent?.id) return;
    await _bindAgent(api, picked);
  }

  // 壳层（会话/员工列表）点会话切绑定：复用本页已建连接，不重连。
  // sessionKey/sessionId 非空=打开的是该员工的非主会话（心跳/任务/定时）：订阅该会话 key
  // （core 发消息落点/实时流转推按它定位）+ 按 sessionId 拉历史；空=普通主会话。
  Future<void> bindFromList(AgentInfo a, {String sessionKey = '', String sessionId = ''}) async {
    _openSessionId = sessionId;
    _openAgentId = a.id;
    // 切回当前已绑的同一员工且同一会话：不 abort、不清空气泡、不重绑。否则会把还在跑的推理中断。
    // 跨项目同名 sessionKey（agent:{id}:main）靠 sessionId 区分：sessionId 不同不能短路（否则不发新订阅致串台）。
    // 界面空时（回前台重连后/通知点开时列表未加载）也不能短路，必须走 _loadHistory 补拉历史。
    if (_agent?.id == a.id && _client != null && _subKey == sessionKey && _subSessionId == sessionId && _chatItems.isNotEmpty) {
      // 短路：不重绑/不清空气泡/不打断在跑推理。但仍轻量拉一次实时状态刷新顶部运行态
      // （切走期间该员工运行态可能已变，不刷会显旧态）。只读 HTTP，不 abort。
      final api0 = _api ?? _mkApi();
      if (api0.configured) {
        try {
          final fresh = await api0.currentAgent();
          if (fresh != null && mounted) {
            setState(() => _agent = fresh);
            _client?.agentRunStatus = fresh.status;
          }
        } catch (_) {}
      }
      return;
    }
    _subKey = sessionKey;
    _subSessionId = sessionId;
    // 切会话：清空输入框草稿（不跨会话残留）。
    _text.clear();
    // 切员工：局部静音按全局默认重置。
    _ttsMuted = _globalMuted;
    _client?.setMuted(_globalMuted);
    final api = _api ?? _mkApi();
    if (!api.configured) return;
    // 切前先停旧员工本地播放 + 压制旧会话在途播报（切走时未播、切回后 core 补推致窜台）。
    // 不 abort：移动端不中断推理。suppressTurn 用 _turnAborted（reply_end 不复位）跨切走/切回仍生效。
    _client?.stopSpeaking();
    _client?.suppressTurn();
    // 切会话=新边界：复位压缩态。compacting 是设备级残留，core 转推 compacting 按会话过滤，
    // 切到 B 后不会再推 A 的 compacting on，但也不会主动推 B 的 off（除非 B 也压缩）。
    // 不复位会把 A 会话的「压缩中」带到 B。新会话默认非压缩中，等 core 真推 B 的 on 再置。
    _client?.compacting = false;
    _compacting = false;
    // 切会话=新边界：复位思考态。core 的 think on=1/on=0 按设备推，复用同一 client 切员工时
    // 上一员工残留的 thinking=true 会带过来，致新员工顶部误显「思考中」。
    _client?.thinking = false;
    // 立即清空旧员工气泡 + 置加载态：从切换瞬间就显「加载中…」，消除网络卡时旧员工消息窜台空窗。
    _historyLoading = true;
    _client?.clearChat();
    // 切员工瞬间就把 client 当前员工 id 置为新员工：core 转推帧带 agentId，本端据此丢弃
    // 切换时间窗内旧员工 A 仍在途的 subtitle/reply_start（防 A 消息串到 B）。
    _client?.currentAgentId = a.id;
    if (mounted) setState(() {});
    // 订阅会话（core 据 sessionKey 定位发消息落点与实时流转推）。
    _client?.subscribeSession(sessionKey, sessionId: sessionId);
    await _bindAgent(api, a, sessionKey: sessionKey, sessionId: sessionId);
  }

  // 项目切换后刷新会话：清空气泡 + 重拉当前员工（按新激活项目）+ 重拉历史。
  // 后端语义：切项目影响后续新建会话归属；该员工在新项目下已有会话则回那条历史，没聊过开新上下文。
  Future<void> refreshSession() async {
    // 不预先清空（避免空白闪烁），由 loadHistory 原子替换为新项目下该员工的历史。
    await _loadAgent(forceHistory: true, replace: true);
  }

  // 群聊页复用常驻连接：暴露 client（订阅/发群文本/收 group_msg）与 api（群历史）。
  IotDeviceClient? get publicClient => _client;
  AgentApi publicApi() => _api ?? _mkApi();
  // 隧道模式标志（Keystore 有 controlUrl）：列表页据此决定「等隧道就绪」还是「回退 LAN」。
  bool get tunnelMode => _tunnelReady;
  // 仅当已连上隧道转发（_liveHost=127.0.0.1）时返回可用 api；未连上返回 null（避免隧道下误用 LAN）。
  AgentApi? publicApiLive() => _liveHost.isNotEmpty ? (_api ?? _mkApi()) : null;
  // 列表页头像解析用：隧道下为 127.0.0.1:forwardPort，与 ws/REST 同一通道。
  String publicLiveHost() => _liveHost.isNotEmpty ? _liveHost : _host.text.trim();
  int? publicLivePort() => _livePort != 0 ? _livePort : int.tryParse(_port.text.trim());

  // 壳层（设置页）入口：扫码绑定 / 隧道管理 / 静音开关。复用本页连接上下文。
  Future<void> openScan() => _scan();
  Future<void> openTunnel() => _openTunnel();

  // 设置页「切换网关」：把选定档案写回当前生效凭证 + 重载 + 重连（复用 _load/_connect）。
  Future<void> switchGateway(GatewayProfile p) async {
    await applyProfile(p);
    // 强制用档案值覆盖 _cfg*（编译期注入值优先级高于 sp），再 _load 读回。
    _host.text = p.host;
    _port.text = p.port;
    _id.text = p.deviceId;
    _token.text = p.token;
    _log('switchGateway -> ${p.label} tunnel=${p.hasTunnel}');
    await _connect();
  }
  // 设置页（全局默认）：读写 _globalMuted + 持久化；并同步当前聊天页局部。
  // 供设置页项目入口拉当前激活项目名。
  Future<String> currentProjectName() async {
    final api = _api ?? _mkApi();
    if (!api.configured) return '';
    try { return await api.currentProjectName(); } catch (_) { return ''; }
  }

  bool globalMutedState() => _globalMuted;
  void setGlobalMuted(bool muted) {
    _globalMuted = muted;
    SharedPreferences.getInstance().then((sp) => sp.setBool('tts_muted', muted));
    _ttsMuted = muted;
    _applyMute();
    if (mounted) setState(() {});
  }

  bool ttsMutedState() => _ttsMuted;

  // 有效静音 = 用户按钮静音 || 会话未激活 || (App 在后台且未开实时对话且未开悬浮球)。任一成立即发 mute on，网关不合成不推 PCM。
  // 开悬浮球或开实时对话时（App 在后台）仍照常播报。
  void _applyMute() {
    final eff = _ttsMuted || !_chatActive || (!_foreground && !_sessionActive && !_fabOn);
    _client?.setMuted(eff);
  }

  void setFabOn(bool on) {
    _fabOn = on;
    _applyMute();
  }

  // shell 通知会话页激活/退出（进聊天页 true，离开/切走 false）。
  // 当前激活会话的 agentId（仅聊天页激活时非空）：供会话列表红点排除当前正在看的会话。
  String get activeAgentId => _chatActive ? (_agent?.id ?? '') : '';
  // 当前绑定员工 id（不依赖聊天页是否可见）：正在聊的会话，列表里该行永远不算未读。
  String get boundAgentId => _agent?.id ?? '';

  // 按 id 找已加载的员工列表里的 AgentInfo（供通知点击跳转对应会话）。
  AgentInfo? findAgentById(String id) {
    for (final a in _agents) {
      if (a.id == id) return a;
    }
    return null;
  }

  void setChatActive(bool active) {
    if (_chatActive == active) return;
    _chatActive = active;
    if (!active) {
      // 退出会话：只停本地播报（停当前段+清已入队未播段）+ mute on 停服务端推 PCM。
      // 不 abort：会话该推理的继续推理（只是不语音播报），下次进入能看到完整结果。
      _client?.stopSpeaking();
      // 停麦：防切出后麦常开→VAD 误起句发 talk_start→core 开新轮 abort 掉旧轮推理（测试时“中断”根因）。
      _client?.stopCapture();
    }
    _applyMute();
    if (active) {
      // 回到会话：解除打断态，让本轮新推的段能播（旧轮段已被 stopSpeaking 的 _playGen++ 作废，不会重播）。
      _client?.resumePlayback();
    }
  }
  // 聊天页局部开关：只改本页 client，不动全局默认。
  void toggleTtsFromSettings() => _toggleTts();

  // 当前打开会话的 sessionId（非主会话拉历史用）与订阅 key（去重用）。
  String _openSessionId = '';
  // 当前打开会话所属员工 id（切员工瞬间 _agent 还是旧的，缓存 key 靠它）。
  String _openAgentId = '';
  // 会话历史原始 rows 内存缓存（key=sessionId 或 agent:<id>）：切回同一会话时秒开 + 增量拉取。
  final Map<String, List<Map<String, dynamic>>> _histCache = {};
  String _subKey = '';
  String _subSessionId = '';

  // 切员工/切会话后重绑 + 拉历史：sessionKey/sessionId 非空=非主会话，按 sessionId 拉历史并订阅 key。
  Future<void> _bindAgent(AgentApi api, AgentInfo a, {String sessionKey = '', String sessionId = ''}) async {
    try {
      await api.bind(a.id);
      // 绑定成功即把 client 当前员工 id 置为本员工：core 转推帧带 agentId，本端据此过滤非当前员工的在途流。
      _client?.currentAgentId = a.id;
      // 改绑成功后立刻再拉一次刷新卡片（契约要求）
      final fresh = await api.currentAgent();
      if (mounted) setState(() => _agent = fresh ?? a);
      // 切员工后同步 client 运行态为新员工真实 status：否则 agentRunStatus 残留上个员工的 running，
      // _notify 会用它覆盖 _agent.status 致顶部一直显运行中。
      _client?.agentRunStatus = (fresh ?? a).status;
      _applyOutputRate(fresh ?? a);
      // 会话未带项目名（如从员工页点员工）才拉全局激活项目名兑底；会话页点开已传真实项目名不覆盖。
      if (_curProject.isEmpty) {
        try {
          final pn = await api.currentProjectName();
          if (mounted) setState(() => _curProject = pn);
        } catch (_) {}
      }
      // 切员工：不预先清空（避免先渲染空白再填的闪烁），由 loadHistory 拿到新员工历史后原子替换。
      await _loadHistory(api, replace: true, sessionId: sessionId);
    } catch (e) {
      // bind/currentAgent 抛异常时 _loadHistory 未执行，bindFromList 预置的 _historyLoading 不会被清
      // → 永久卡「加载中…」。这里兜底清加载态（_loadHistory 正常路径已自行清，不冲突）。
      _historyLoading = false;
      if (mounted) setState(() {});
      _snack('切换失败: $e');
    }
  }

  // 全局 TTS 自动播报总开关：静音/恢复。字幕不受影响（独立上屏），麦克风采集照常。
  // 聊天页局部：只改本页 client.ttsMuted，不写全局默认（不持久化）。
  void _toggleTts() {
    final c = _client;
    if (c == null) return;
    final v = !c.ttsMuted;
    setState(() => _ttsMuted = v);
    _applyMute();
  }

  void _snack(String m) {
    if (mounted) showTopToast(context, m);
  }

  Future<void> _toggleTalk() async {
    final c = _client;
    if (c == null) return;
    // 正在播报：点一下即打断（停本地播放 + 通知网关中止推理），不关麦、不切会话。
    if (_speaking) {
      await _stopSpeaking();
      return;
    }
    if (_sessionActive) {
      await c.stopSession();
    } else {
      await c.startTalk();
    }
  }

  // 拍照/相册：取 JPEG 作为非通话二进制帧上行（与 ESP32 同路）
  @override
  void didChangeAppLifecycleState(AppLifecycleState s) {
    if (s == AppLifecycleState.resumed) _foreground = true;
    else if (s == AppLifecycleState.paused) _foreground = false;
    // 前后台切换联动播报：退后台发 mute on（网关不推），回前台按会话激活态恢复。
    _applyMute();
    // 拍照/切后台时 Android 会挂起 Dart Timer，_armReconnect 的 3s 重连定时器被暂停，
    // 回前台不会立即重连。这里回前台时若已断开则走 _connect()（而非 client.connect()）：
    // 重新走 _p2pForward 评估 LAN/隧道，保证切网（WiFi↔5G）后能从 LAN host 切到隧道。
    if (s == AppLifecycleState.resumed) {
      final c = _client;
      if (c == null) return;
      debugPrint('[LIFE] resumed recording=${c.recording} state=${c.state} connecting=$_connecting');
      // HTTP 补历史与 ws/录音无关，无条件先拉（后台期间网关侧新产生的消息）。
      // 不能放在 recording 判断之后：录音态卡 true 会连带挡掉补历史，回前台看不到最新消息。
      // 带当前打开会话 id：回前台可能正在切会话，不带 sessionId 会拉默认主会话而非当前会话 → 新消息不显。
      _loadHistory(_mkApi(), force: true, sessionId: _openSessionId);
      // 录音中（连续实时会话活跃）不重建 ws（避免打断录音）。
      if (c.recording) return;
      // 回前台一律强制重建连接：后台会挂起 Dart Timer，lastRxMs 停在后台前时刻，
      // 后台停留 <20s 时 healthy 会误判「连接活着」，但 ws 实际已被系统半开断开，
      // 不重建就收不到实时下行帧（退出重进=重建才正常）。_connecting 去抖防 MIUI 抖动并发。
      _connect();
    }
  }

  // 当前状态阶段（优先级：离线 > 思考 > 说话 > 聆听 > 在线）
  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _watcher?.dispose();
    _fabSub?.cancel();
    _pulse.dispose();
    _sub?.cancel();
    _client?.dispose();
    _host.dispose();
    _port.dispose();
    _id.dispose();
    _token.dispose();
    _text.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final online = _state == ConnState.online;
    debugPrint('[TITLE-BUILD] online=$online _curProject=[$_curProject] role=${_agent?.roleName}');
    return Scaffold(
      backgroundColor: ThemePalette.of(context).scaffoldBg,
      appBar: AppBar(
        backgroundColor: ThemePalette.of(context).surface,
        foregroundColor: Theme.of(context).colorScheme.onSurface,
        elevation: 0,
        leadingWidth: 40,
        titleSpacing: 0,
        leading: widget.fromList
            ? IconButton(
                padding: EdgeInsets.zero,
                visualDensity: VisualDensity.compact,
                icon: const Icon(Icons.arrow_back),
                onPressed: () => widget.onBack?.call())
            : null,
        title: online
            ? buildAgentTitleCard(context, _agent, () {}, (a) => _agentAvatar(a, 32), statusText: _titleStatus().$1, statusColor: _titleStatus().$2, badge: _sessionBadge, projectName: _curProject)
            : const Text('AI驾驶舱 移动端', style: TextStyle(fontWeight: FontWeight.w600)),
        actions: [
          if (online) IconButton(
            onPressed: _toggleTts,
            icon: Icon(_ttsMuted ? Icons.volume_off : Icons.volume_up),
            tooltip: _ttsMuted ? '开启语音播报' : '关闭语音播报',
          ),
          if (online) IconButton(
            onPressed: _newSession,
            icon: const Icon(Icons.add_comment_outlined),
            tooltip: '新建会话',
          ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator(color: kSeed))
          : online ? _buildConnected() : _buildDisconnected(),
    );
  }

  // UI 渲染方法（引导页/聊天区/输入区/预览/头像）拆到 main_view.dart（main 超 800 行）。

  // 会话类型徽标（定时/任务/心跳）：壳层打开该类会话时 setSessionBadge 设置，普通员工会话为空。
  String _sessionBadge = '';
  // 当前会话所属项目名（聊天页标题岗位名后「· 项目名」）。点开会话时由壳层传入会话真实项目，
  // 不用全局激活项目（否则列表显 A 项目、点进去标题显全局激活的 B 项目，对不上）。
  String _curProject = '';
  void setSessionProject(String project) {
    if (mounted) setState(() => _curProject = project);
    else _curProject = project;
  }
  void setSessionBadge(String badge) {
    if (_sessionBadge == badge) return;
    if (mounted) setState(() => _sessionBadge = badge);
    else _sessionBadge = badge;
  }
}
