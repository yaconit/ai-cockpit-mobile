import 'package:flutter/material.dart';

import 'agent_api.dart';
import 'agent_list_page.dart';
import 'app_list_page.dart';
import 'conn_diag.dart';
import 'group_chat_page.dart';
import 'list_api.dart';
import 'main.dart';
import 'notif_service.dart';
import 'project_list_page.dart';
import 'session_list_page.dart';
import 'settings_page.dart';
import 'task_list_page.dart';

/// 首页壳：底部四标签（会话 / 员工 / 项目 / 设置），仿微信底部栏。
/// 连接由常驻的聊天页（DevicePage）持有，只建一次；点员工只切绑定 + 显示聊天页，不重连。
/// 群聊不再单独栏目，群会话合并进「会话」列表（对齐 PC 端 sessions 页签）。
class HomeShell extends StatefulWidget {
  const HomeShell({super.key});

  @override
  State<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends State<HomeShell> {
  int _index = 0;
  // 常驻聊天页（连接只建一次）。chatVisible=true 时盖在员工列表上。
  final GlobalKey<DevicePageState> _chatKey = GlobalKey<DevicePageState>();
  final GlobalKey<SessionListPageState> _sessionKey = GlobalKey<SessionListPageState>();
  final GlobalKey<AgentListPageState> _agentKey = GlobalKey<AgentListPageState>();
  final GlobalKey<TaskListPageState> _taskKey = GlobalKey<TaskListPageState>();
  final GlobalKey<AppListPageState> _appKey = GlobalKey<AppListPageState>();
  bool _chatVisible = false;
  // 进入聊天页前所在的底部标签（0=会话 / 1=员工）：退出聊天页时回到该标签。
  int _chatReturnIndex = 1;

  @override
  void initState() {
    super.initState();
    // 点「完成」通知直接打开对应员工会话（payload=agentId）。
    NotifService.instance.onOpenAgent = (payload) {
      if (!mounted || payload.isEmpty) return;
      // payload = agentId|sessionId|sessionKey|project（后三段可为空）。
      final parts = payload.split('|');
      final agentId = parts.isNotEmpty ? parts[0] : '';
      final sessionId = parts.length > 1 ? parts[1] : '';
      final sessionKey = parts.length > 2 ? parts[2] : '';
      final project = parts.length > 3 ? parts[3] : '';
      if (agentId.isEmpty) return;
      final st = _chatKey.currentState;
      // 聊天页 _agents 可能未加载（通知来时未进过员工列表）：取不到就用 agentId 构造最小 AgentInfo，
      // bindFromList 只需 id，绑定后 currentAgent 会刷出真实名称。
      final a = st?.findAgentById(agentId) ?? AgentInfo(id: agentId, name: '', avatar: '');
      // 带 sessionId 精确打开该会话（跨项目不串、历史完整）；无 sessionId 退回按员工打开。
      _openEmployee(a, sessionKey: sessionKey, sessionId: sessionId, project: project);
    };
  }

  // 弹出切换项目页（会话页顶部项目名 / 设置页都走这里）。切完刷新各列表。
  void _openProjects() {
    Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => ProjectListPage(
        host: () => _chatKey.currentState,
        onProjectSwitched: () {
          _sessionKey.currentState?.refresh();
          _agentKey.currentState?.refresh();
          _taskKey.currentState?.refresh();
        },
      ),
    ));
  }

  void _openEmployee(AgentInfo a, {String badge = '', String sessionKey = '', String sessionId = '', String project = ''}) {
    final st = _chatKey.currentState;
    if (st != null) {
      st.setSessionBadge(badge);
      st.setSessionProject(project);
      st.bindFromList(a, sessionKey: sessionKey, sessionId: sessionId);
      st.setChatActive(true);
    }
    // 记住来源标签（会话页点员工=0，员工页点员工=1），退出聊天页时回到它。
    _chatReturnIndex = _index;
    // 聊天页在「员工」标签(index1)的 Stack 里：切到该标签并显示聊天页。
    setState(() { _index = 1; _chatVisible = true; });
  }

  // 退出聊天页：回到进入前的来源标签（会话页或员工页）。
  void _closeChat() {
    _chatKey.currentState?.setChatActive(false);
    setState(() { _chatVisible = false; _index = _chatReturnIndex; });
  }

  // 群聊天页：复用常驻连接（host 提供 DevicePageState）。群聊不语音播报；打开群聊时
  // 单聊页被盖住（不可见），client 应视为未激活（不推不播）。
  // 定时/任务/心跳会话：等同打开该员工的聊天页，但订阅的是该会话本身（sessionKey/sessionId）：
  // 看的就是该会话历史、发消息也落该会话（与主会话内容互不串）。头部加类型徽标。
  void _openSession(RecentSession s) {
    final st = _chatKey.currentState;
    final a = st?.findAgentById(s.agentId) ?? AgentInfo(id: s.agentId, name: '', avatar: '');
    final badge = s.isCron ? '定时' : (s.isHeartbeat ? '心跳' : (s.isTask ? '任务' : ''));
    _openEmployee(a, badge: badge, sessionKey: s.sessionKey, sessionId: s.sessionId, project: s.projectName);
  }

  void _openGroup(GroupInfo g) {
    _chatKey.currentState?.setChatActive(false);
    Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => GroupChatPage(group: g, host: () => _chatKey.currentState),
    )).then((_) {
      // 退回后若单聊页仍显示（_chatVisible）则恢复激活。
      _chatKey.currentState?.setChatActive(_chatVisible);
    });
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      // 聊天页显示时拦截返回手势：只回列表，不退出 App。列表/其它标签正常退出。
      canPop: !_chatVisible,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _closeChat();
      },
      child: Scaffold(
      backgroundColor: Theme.of(context).scaffoldBackgroundColor,
      body: IndexedStack(
        index: _index,
        children: [
          // 会话标签：当前激活项目下最近的 agent + group 会话混排。
          SessionListPage(
            key: _sessionKey,
            host: () => _chatKey.currentState,
            onOpenAgent: _openEmployee,
            onOpenGroup: _openGroup,
            onOpenSession: _openSession,
            onOpenProjects: _openProjects,
          ),
          // 员工标签：底层常驻聊天页（持有连接），上层员工列表；点员工切绑定并显示聊天页。
          Stack(
            children: [
              DevicePage(
                key: _chatKey,
                fromList: true,
                onBack: _closeChat,
                onAgentsChanged: () {
                  _sessionKey.currentState?.refresh();
                  _agentKey.currentState?.refresh();
                },
                onSessionsChanged: () {
                  _sessionKey.currentState?.refresh();
                },
                onConnected: () {
                  // 连接就绪（含切网关后重连）：刷会话/员工/任务/应用，重新加载当前网关数据。
                  _sessionKey.currentState?.refresh();
                  _agentKey.currentState?.refresh();
                  _taskKey.currentState?.refresh();
                  _appKey.currentState?.refresh();
                },
                onProjectSwitch: () {
                  _sessionKey.currentState?.refresh();
                  _agentKey.currentState?.refresh();
                  _taskKey.currentState?.refresh();
                  _chatKey.currentState?.refreshSession();
                },
              ),
              if (!_chatVisible)
                AgentListPage(key: _agentKey, onSelect: _openEmployee, host: () => _chatKey.currentState),
            ],
          ),
          AppListPage(
            key: _appKey,
            host: () => _chatKey.currentState,
          ),
          TaskListPage(
            key: _taskKey,
            host: () => _chatKey.currentState,
          ),
          SettingsPage(
            chat: () => _chatKey.currentState,
          ),
        ],
      ),
      bottomNavigationBar: _chatVisible
          ? null // 聊天页全屏：不显示底部导航栏（仅列表页显示）。
          : NavigationBar(
        selectedIndex: _index,
        onDestinationSelected: (i) => setState(() {
          if (i != _index && _chatVisible) _chatKey.currentState?.setChatActive(false);
          _index = i;
          if (i == 1) _chatVisible = false; // 回到员工标签默认显示列表
        }),
        backgroundColor: Theme.of(context).colorScheme.surface,
        indicatorColor: kSeed.withValues(alpha: 0.12),
        labelBehavior: NavigationDestinationLabelBehavior.alwaysShow,
        destinations: const [
          NavigationDestination(icon: Icon(Icons.chat_bubble_outlined), selectedIcon: Icon(Icons.chat_bubble), label: '会话'),
          NavigationDestination(icon: Icon(Icons.people_outlined), selectedIcon: Icon(Icons.people), label: '员工'),
          NavigationDestination(icon: Icon(Icons.apps_outlined), selectedIcon: Icon(Icons.apps), label: '应用'),
          NavigationDestination(icon: Icon(Icons.task_alt_outlined), selectedIcon: Icon(Icons.task_alt), label: '任务'),
          NavigationDestination(icon: Icon(Icons.settings_outlined), selectedIcon: Icon(Icons.settings), label: '设置'),
        ],
      ),
      ),
    );
  }
}

class _PlaceholderPage extends StatelessWidget {
  const _PlaceholderPage({required this.title});
  final String title;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        backgroundColor: kSeed,
        foregroundColor: Colors.white,
        elevation: 0,
        title: Text(title, style: const TextStyle(fontWeight: FontWeight.w600)),
      ),
      body: Center(
        child: Text('$title（待开发）', style: TextStyle(color: Colors.grey.shade500)),
      ),
    );
  }
}
