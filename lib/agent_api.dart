import 'dart:convert';
import 'dart:io';

/// 员工（对话智能体）展示信息：id / 昵称 / 头像 / 运行状态。
class AgentInfo {
  const AgentInfo({
    required this.id,
    required this.name,
    this.avatar = '',
    this.roleName = '',
    this.status = '',
    this.grp = '',
    this.outputRate = 0,
  });

  final String id;
  final String name;
  final String avatar;
  final String roleName;
  final String status;
  // 员工所属分组（AgentRow.grp，可能空串 = 未分组）。
  final String grp;
  // TTS 输出采样率（Hz），0 = 未提供（播放器回退 16000）。
  final int outputRate;

  static AgentInfo fromJson(Map<String, dynamic> v) {
    String s(String k) => (v[k] ?? '').toString();
    return AgentInfo(
      id: s('id').isNotEmpty ? s('id') : s('agentId'),
      name: s('name'),
      avatar: s('avatar'),
      roleName: s('roleName'),
      status: s('status'),
      grp: s('grp'),
      outputRate: (v['outputRate'] as num?)?.toInt() ?? 0,
    );
  }

  AgentInfo copyWith({String? status}) => AgentInfo(
        id: id,
        name: name,
        avatar: avatar,
        roleName: roleName,
        status: status ?? this.status,
        grp: grp,
        outputRate: outputRate,
      );
}

/// 设备网关（与 /device/ws 同 host:port）上的 REST 接口，鉴权走 query ?id=&token=，
/// 与 WS 同口径（设备令牌）。契约见后端 commit eb4c23ab。
class AgentApi {
  AgentApi({
    required this.host,
    required this.port,
    required this.deviceId,
    required this.token,
  });

  final String host;
  final int port;
  final String deviceId;
  final String token;

  bool get configured => host.isNotEmpty && token.isNotEmpty && deviceId.isNotEmpty;

  String get _base => 'http://$host:$port';

  String get _q => 'id=${Uri.encodeQueryComponent(deviceId)}&token=${Uri.encodeQueryComponent(token)}';

  Future<(int, String)> _do(String method, String path, Object? body, {String extraQ = ''}) async {
    final url = Uri.parse('$_base$path?$_q$extraQ');
    final req = await HttpClient().openUrl(method, url);
    req.headers.set(HttpHeaders.acceptHeader, 'application/json');
    req.persistentConnection = false;
    if (body != null) {
      req.headers.contentType = ContentType.json;
      req.write(jsonEncode(body));
    }
    final resp = await req.close().timeout(const Duration(seconds: 8));
    final text = await resp.transform(utf8.decoder).join().timeout(const Duration(seconds: 8));
    return (resp.statusCode, text);
  }

  Future<Map<String, dynamic>> _call(String method, String path, {Object? body, String extraQ = ''}) async {
    final (status, text) = await _do(method, path, body, extraQ: extraQ);
    if (status >= 400) {
      String msg = 'HTTP $status';
      try {
        final j = jsonDecode(text);
        if (j is Map) {
          msg = (j['error'] ?? j['msg'] ?? msg).toString();
        } else if (text.trim().isNotEmpty) {
          msg = text.trim();
        }
      } catch (_) {
        if (text.trim().isNotEmpty) msg = text.trim();
      }
      throw AgentApiException(msg);
    }
    final v = jsonDecode(text);
    if (v is! Map<String, dynamic>) throw AgentApiException('bad payload');
    if (v['ok'] != true) {
      throw AgentApiException((v['error'] ?? v['msg'] ?? 'unknown').toString());
    }
    return v;
  }

  /// 当前设备绑定的对话员工：GET /device/agent?id=&token=
  /// 未绑定：agentId/name/avatar 空串、status=idle → 返回 null。
  Future<AgentInfo?> currentAgent() async {
    final v = await _call('GET', '/device/agent');
    final id = (v['agentId'] ?? '').toString();
    if (id.isEmpty) return null;
    return AgentInfo.fromJson({...v, 'id': id});
  }

  /// 可选员工列表：GET /device/agents?id=&token= → { ok, agents:[{id,name,avatar}] }
  Future<List<AgentInfo>> listAgents() async {
    final v = await _call('GET', '/device/agents');
    final list = v['agents'];
    if (list is! List) return const [];
    return list
        .whereType<Map<String, dynamic>>()
        .map(AgentInfo.fromJson)
        .where((a) => a.id.isNotEmpty)
        .toList();
  }

  /// 改绑对话员工：PUT /device/route?id=&token=  body {agentId}（空=解绑）
  Future<void> bind(String agentId) async {
    await _call('PUT', '/device/route', body: {'agentId': agentId});
  }

  /// 当前激活项目下最近聊过的会话（仅 agent 会话，updated_at 倒序）：
  /// GET /device/sessions/recent?id=&token=&limit=20
  Future<List<RecentSession>> listRecentSessions({int limit = 20, bool all = false}) async {
    final q = '&limit=$limit' + (all ? '&all=1' : '');
    final v = await _call('GET', '/device/sessions/recent', extraQ: q);
    final list = v['sessions'];
    if (list is! List) return const [];
    return list.whereType<Map<String, dynamic>>().map(RecentSession.fromJson).toList();
  }

  /// 新建会话（轮转当前绑定员工的主会话）：POST /device/session/new?id=&token=
  /// 新建会话（轮转当前绑定员工的主会话）：POST /device/session/new?id=&token=。返回新会话 id。
  Future<String> newSession() async {
    final v = await _call('POST', '/device/session/new');
    return (v['id'] as String?) ?? '';
  }

  /// 只停当前这轮的语音播报（停 TTS 合成+PCM），不中止推理：POST /device/stop_tts?id=&token=
  Future<void> stopTts() async {
    await _call('POST', '/device/stop_tts');
  }

  /// 当前绑定员工主会话的历史消息：GET /device/history?id=&token=
  /// 返回 [{role, content, seq}]，调用方按 role 分气泡。
  /// since>=0 时只返回 seq>since 的新增行（增量拉取，省流量）；缺省全量。
  Future<List<Map<String, dynamic>>> history({int since = -1}) async {
    final q = since >= 0 ? '&since=$since' : '';
    final v = await _call('GET', '/device/history', extraQ: q);
    final list = v['messages'];
    if (list is! List) return const [];
    return list.whereType<Map<String, dynamic>>().toList();
  }

  /// 按 sessionId 拉任意会话历史（定时/任务会话点开只读）：GET /device/session/history?sid=
  /// since>=0 时只返回 seq>since 的新增行。
  Future<List<Map<String, dynamic>>> sessionHistory(String sid, {int since = -1}) async {
    final q = since >= 0 ? '&sid=$sid&since=$since' : '&sid=$sid';
    final v = await _call('GET', '/device/session/history', extraQ: q);
    final list = v['messages'];
    if (list is! List) return const [];
    return list.whereType<Map<String, dynamic>>().toList();
  }

  /// 群列表：GET /device/groups?id=&token= → { ok, groups:[{id,name,avatar,memberCount}] }
  Future<List<GroupInfo>> listGroups() async {
    final v = await _call('GET', '/device/groups');
    final list = v['groups'];
    if (list is! List) return const [];
    return list
        .whereType<Map<String, dynamic>>()
        .map(GroupInfo.fromJson)
        .where((g) => g.id.isNotEmpty)
        .toList();
  }

  /// 群历史消息：GET /device/group/history?id=&token=&groupId=<gid>
  /// 返回 [{seq, senderId, senderName, senderType, content, ts}]。
  Future<List<Map<String, dynamic>>> groupHistory(int groupId) async {
    final v = await _call('GET', '/device/group/history', extraQ: '&groupId=$groupId');
    final list = v['messages'];
    if (list is! List) return const [];
    return list.whereType<Map<String, dynamic>>().toList();
  }

  /// 项目列表：GET /device/projects?id=&token= → { ok, projects:[{id,name,description,status,progress,presence}] }
  Future<List<ProjectInfo>> listProjects() async {
    final v = await _call('GET', '/device/projects');
    final list = v['projects'];
    if (list is! List) return const [];
    return list
        .whereType<Map<String, dynamic>>()
        .map(ProjectInfo.fromJson)
        .where((p) => p.id != 0)
        .toList();
  }

  /// 切换当前项目：POST /device/project/switch?id=&token=  body {projectId}
  Future<void> switchProject(int projectId) async {
    await _call('POST', '/device/project/switch', body: {'projectId': projectId});
  }

  /// 当前激活项目名：GET /device/project/current（core 与 PC 同源：真实 active 优先，否则沙箱根目录名合成）。
  Future<String> currentProjectName() async {
    final v = await _call('GET', '/device/project/current');
    return (v['name'] as String?) ?? '';
  }

  /// 「全部项目」开关真值（后端 system_meta 全局共享，与 PC 同源）：GET /device/projects/show-all
  Future<bool> showAllProjects() async {
    final v = await _call('GET', '/device/projects/show-all');
    return v['showAll'] == true;
  }

  /// 写「全部项目」开关：POST /device/projects/show-all body {showAll}
  Future<void> setShowAllProjects(bool on) async {
    await _call('POST', '/device/projects/show-all', body: {'showAll': on});
  }

  /// 删除某条会话（左滑删除）：POST /device/session/delete body {sessionId}。
  Future<void> deleteSession(String sessionId) async {
    await _call('POST', '/device/session/delete', body: {'sessionId': sessionId});
  }

  /// 设置项目在线/离线状态：POST /device/project/presence body {projectId, presence:"online"|"offline"}
  Future<void> setProjectPresence(int projectId, String presence) async {
    await _call('POST', '/device/project/presence', body: {'projectId': projectId, 'presence': presence});
  }

  /// 当前激活项目的任务列表：GET /device/tasks?id=&token=
  /// 返回 {ok, tasks:[{id, summary, status, activeStep, engineState, startedAt, updatedAt}]}。
  Future<List<TaskInfo>> listTasks() async {
    final v = await _call('GET', '/device/tasks');
    final list = v['tasks'];
    if (list is! List) return const [];
    return list.whereType<Map<String, dynamic>>().map(TaskInfo.fromJson).toList();
  }

  /// 某任务的执行步骤：GET /device/task/steps?tid=&id=&token=
  /// 返回 {ok, steps:[{stepIndex, title, agentName, status, result}]}。
  Future<List<StepInfo>> taskSteps(int tid) async {
    final v = await _call('GET', '/device/task/steps', extraQ: '&tid=$tid');
    final list = v['steps'];
    if (list is! List) return const [];
    return list.whereType<Map<String, dynamic>>().map(StepInfo.fromJson).toList();
  }

  /// 应用列表（PC 端接入的应用）：GET /device/apps?id=&token=
  /// 返回 {ok, apps:[{id,name,group,emoji,description,version,status,hasUi,running,port,configPort}]}。
  Future<List<AppInfo>> listApps() async {
    final v = await _call('GET', '/device/apps');
    final list = v['apps'];
    if (list is! List) return const [];
    return list.whereType<Map<String, dynamic>>().map(AppInfo.fromJson).toList();
  }

  /// 启动应用：POST /device/apps/{id}/start?id=&token=
  Future<void> startApp(String id) async {
    await _call('POST', '/device/apps/$id/start');
  }

  /// 停止应用：POST /device/apps/{id}/stop?id=&token=
  Future<void> stopApp(String id) async {
    await _call('POST', '/device/apps/$id/stop');
  }
}

/// 最近会话（当前激活项目下聊过的 agent/group 会话）：agentId / groupId / sessionId / title / updatedAt / sessionType。
class RecentSession {
  const RecentSession({
    required this.agentId,
    this.groupId = 0,
    this.sessionId = '',
    this.sessionKey = '',
    this.title = '',
    this.updatedAt = 0,
    this.sessionType = 'agent',
    this.status = '',
    this.projectName = '',
  });

  final String agentId;
  final int groupId;
  final String sessionId;
  final String sessionKey; // 会话 key（agent:main / heartbeat:xxx:main / task:xxx）：订阅用
  final String title;
  final int updatedAt;
  final String sessionType; // agent | group | task | cron
  final String status; // 运行态 running/idle（后端返回）
  final String projectName; // 所属项目名（全部项目模式下区分会话来源）

  bool get isGroup => sessionType == 'group';
  bool get isTask => sessionType == 'task';
  bool get isCron => sessionType == 'cron';
  bool get isHeartbeat => sessionType == 'heartbeat';
  bool get isManaged => isTask || isCron || isHeartbeat; // 定时/任务/心跳会话：不可设为主会话，点开走只读历史页

  static RecentSession fromJson(Map<String, dynamic> v) {
    return RecentSession(
      agentId: (v['agentId'] ?? '').toString(),
      groupId: (v['groupId'] as num?)?.toInt() ?? 0,
      sessionId: (v['sessionId'] ?? '').toString(),
      sessionKey: (v['sessionKey'] ?? '').toString(),
      title: (v['title'] ?? '').toString(),
      updatedAt: (v['updatedAt'] as num?)?.toInt() ?? 0,
      sessionType: (v['sessionType'] ?? 'agent').toString(),
      status: (v['status'] ?? '').toString(),
      projectName: (v['projectName'] ?? '').toString(),
    );
  }
}

/// 群展示信息：id / 名称 / 头像 / 成员数。
class GroupInfo {
  const GroupInfo({
    required this.id,
    required this.name,
    this.avatar = '',
    this.memberCount = 0,
  });

  final String id;
  final String name;
  final String avatar;
  final int memberCount;

  static GroupInfo fromJson(Map<String, dynamic> v) {
    String s(String k) => (v[k] ?? '').toString();
    return GroupInfo(
      id: s('id').isNotEmpty ? s('id') : s('groupId'),
      name: s('name'),
      avatar: s('avatar'),
      memberCount: (v['memberCount'] as num?)?.toInt() ?? 0,
    );
  }
}

/// 项目展示信息：id / 名称 / 描述 / 状态 / 进度 / 在线。
class ProjectInfo {
  const ProjectInfo({
    required this.id,
    required this.name,
    this.description = '',
    this.status = '',
    this.progress = '',
    this.presence = '',
    this.createdAt = '',
    this.updatedAt = '',
    this.activatedAt = '',
    this.hasActive = false,
  });

  final int id;
  final String name;
  final String description;
  final String status;
  final String progress;
  final String presence;
  final String createdAt;
  final String updatedAt;
  // 激活时间（core projects.activated_at，serde 名 activatedAt）：项目列表按此逆序排。
  final String activatedAt;
  // 该项目下是否有会话正在跑（core hasActive：sessions 存在非陈旧 running 会话）：移动端显「工作中」徽标。
  final bool hasActive;

  static ProjectInfo fromJson(Map<String, dynamic> v) {
    return ProjectInfo(
      id: (v['id'] as num?)?.toInt() ?? 0,
      name: (v['name'] ?? '').toString(),
      description: (v['description'] ?? '').toString(),
      status: (v['status'] ?? '').toString(),
      progress: (v['progress'] ?? '').toString(),
      presence: (v['presence'] ?? '').toString(),
      createdAt: (v['createdAt'] ?? v['created_at'] ?? '').toString(),
      updatedAt: (v['updatedAt'] ?? v['updated_at'] ?? '').toString(),
      activatedAt: (v['activatedAt'] ?? v['activated_at'] ?? '').toString(),
      hasActive: v['hasActive'] == true || v['has_active'] == true,
    );
  }
}

/// 任务（当前激活项目下）：id / 摘要 / 状态 / 当前活动步骤 / 引擎态 / 起止时间。
class TaskInfo {
  const TaskInfo({
    required this.id,
    this.summary = '',
    this.status = '',
    this.activeStep = 0,
    this.engineState = '',
    this.startedAt = '',
    this.updatedAt = '',
    this.createdAt = '',
    this.completedAt = '',
  });

  final int id;
  final String summary;
  final String status;
  final int activeStep; // step_index（0 基）；-1=无活动步（已归档/完成）。
  final String engineState;
  final String startedAt;
  final String updatedAt;
  final String createdAt;
  final String completedAt;

  static TaskInfo fromJson(Map<String, dynamic> v) {
    return TaskInfo(
      id: (v['id'] as num?)?.toInt() ?? 0,
      summary: (v['summary'] ?? '').toString(),
      status: (v['status'] ?? '').toString(),
      activeStep: (v['activeStep'] as num?)?.toInt() ?? 0,
      engineState: (v['engineState'] ?? '').toString(),
      startedAt: (v['startedAt'] ?? '').toString(),
      updatedAt: (v['updatedAt'] ?? '').toString(),
      createdAt: (v['createdAt'] ?? '').toString(),
      completedAt: (v['completedAt'] ?? '').toString(),
    );
  }
}

/// 任务步骤：序号 / 标题 / 执行员工 / 状态 / 结果摘要。
class StepInfo {
  const StepInfo({
    this.stepIndex = 0,
    this.title = '',
    this.agentName = '',
    this.status = '',
    this.result = '',
  });

  final int stepIndex;
  final String title;
  final String agentName;
  final String status;
  final String result;

  static StepInfo fromJson(Map<String, dynamic> v) {
    return StepInfo(
      stepIndex: (v['stepIndex'] as num?)?.toInt() ?? 0,
      title: (v['title'] ?? '').toString(),
      agentName: (v['agentName'] ?? '').toString(),
      status: (v['status'] ?? '').toString(),
      result: (v['result'] ?? '').toString(),
    );
  }
}

/// 应用（PC 端接入的应用）：id / 名称 / 分组 / emoji / 描述 / 版本 / 状态 / 是否有 UI / 运行态 / 端口。
class AppInfo {
  const AppInfo({
    required this.id,
    required this.name,
    this.group = '',
    this.emoji = '',
    this.description = '',
    this.version = '',
    this.status = '',
    this.hasUi = false,
    this.running = 'stopped',
    this.port = 0,
    this.configPort = 0,
  });

  final String id;
  final String name;
  final String group;
  final String emoji;
  final String description;
  final String version;
  final String status; // draft | ready
  final bool hasUi;
  final String running; // stopped | running | starting | crashed
  final int port; // 实际运行端口（running 时非 0）
  final int configPort; // manifest 配置端口（未运行时回落）

  bool get isRunning => running == 'running';
  // 打开应用 UI 用端口：运行中用实际端口，否则用配置端口。
  int get effectivePort => port != 0 ? port : configPort;

  static AppInfo fromJson(Map<String, dynamic> v) {
    return AppInfo(
      id: (v['id'] ?? '').toString(),
      name: (v['name'] ?? '').toString(),
      group: (v['group'] ?? '').toString(),
      emoji: (v['emoji'] ?? '').toString(),
      description: (v['description'] ?? '').toString(),
      version: (v['version'] ?? '').toString(),
      status: (v['status'] ?? '').toString(),
      hasUi: v['hasUi'] == true,
      running: (v['running'] ?? 'stopped').toString(),
      port: (v['port'] as num?)?.toInt() ?? 0,
      configPort: (v['configPort'] as num?)?.toInt() ?? 0,
    );
  }
}

class AgentApiException implements Exception {
  const AgentApiException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// 头像值校验（口径同 web/src/utils/agent-avatar.ts + base64-image.ts）：
/// 只接受 URL / data URI / 路径 / 纯 base64，过滤 "AI Agent" 之类的垃圾值。
final RegExp _avatarValueRe = RegExp(r'^(https?://|data:/|/|\.\.?/|\d)');
final RegExp _pureBase64Re = RegExp(r'^[A-Za-z0-9+/=]{20,}$');

String? validAvatar(String? v) {
  final s = v?.trim();
  if (s == null || s.isEmpty || !_avatarValueRe.hasMatch(s)) return null;
  if (s.startsWith('data:')) return s;
  if (_pureBase64Re.hasMatch(s.trim())) return 'data:image/png;base64,${s.trim()}';
  return s;
}
