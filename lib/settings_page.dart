import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'conn_diag.dart';
import 'main.dart';
import 'theme_mode.dart';

/// 设置页：扫码绑定 / 隧道管理 / 语音播报静音。连接相关动作走聊天页（连接层）上下文。
class SettingsPage extends StatelessWidget {
  const SettingsPage({super.key, required this.chat, this.onOpenProjects, this.onSessionsChanged});
  // 提供常驻聊天页 state（连接层）。null = 尚未就绪。
  final DevicePageState? Function() chat;
  // 打开项目列表页（项目从底部 tab 移到设置，点击 push 打开）。
  final VoidCallback? onOpenProjects;
  // 切换「全部项目」后刷新会话列表。
  final VoidCallback? onSessionsChanged;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        backgroundColor: Theme.of(context).colorScheme.surface,
        foregroundColor: Theme.of(context).colorScheme.onSurface,
        elevation: 0,
        title: const Text('设置', style: TextStyle(fontWeight: FontWeight.w600)),
      ),
      body: ListView(
        children: [
          _tile(context, Icons.qr_code_scanner, '扫码绑定', '扫描配网码连接网关', () => chat()?.openScan()),
          if (onOpenProjects != null)
            _ProjectTile(onOpenProjects: onOpenProjects!, chat: chat),
          _AllProjectsTile(onSessionsChanged: onSessionsChanged),
          _tile(context, Icons.hub_outlined, '隧道管理', '查看/重连外网隧道', () => chat()?.openTunnel()),
          _MutedTile(chat: chat),
          const _SimTile(),
          const _ThemeTile(),
        ],
      ),
    );
  }

  Widget _tile(BuildContext context, IconData icon, String title, String sub, VoidCallback onTap) {
    final fg = Theme.of(context).colorScheme.onSurface;
    return ListTile(
      leading: Icon(icon, color: kSeed),
      title: Text(title, style: TextStyle(fontSize: 15, color: fg)),
      subtitle: Text(sub, style: TextStyle(fontSize: 12, color: Colors.grey.shade500)),
      trailing: const Icon(Icons.chevron_right, color: Colors.grey),
      onTap: onTap,
    );
  }
}

// 当前号码：选本机 SIM 卡（双卡选哪张），选中卡持久化存 sp，供 AI 发短信/拨号时用这张卡。
class _SimTile extends StatefulWidget {
  const _SimTile();
  @override
  State<_SimTile> createState() => _SimTileState();
}

class _SimTileState extends State<_SimTile> {
  static const _sim = MethodChannel('com.cockpit/cockpit/sim');
  static const _spKey = 'ckmob_sim_sub_id';
  List<Map<String, dynamic>> _sims = [];
  int? _selSubId;
  bool _loading = false;

  Future<void> _loadSims() async {
    setState(() => _loading = true);
    final st = await Permission.phone.request();
    if (!st.isGranted) {
      if (mounted) setState(() => _loading = false);
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('未授予读取电话权限，无法列出 SIM 卡')));
      return;
    }
    // AI 发短信需静默发短信权限（CALL_PHONE 已随 Permission.phone 申请）。
    await Permission.sms.request();
    try {
      final raw = await _sim.invokeMethod<List<dynamic>>('listSims') ?? const [];
      final list = raw.cast<Map<dynamic, dynamic>>().map((e) => e.cast<String, dynamic>()).toList();
      final sp = await SharedPreferences.getInstance();
      final saved = sp.getInt(_spKey);
      if (mounted) {
        setState(() {
          _sims = list;
          _loading = false;
          final valid = saved != null && list.any((s) => (s['id'] as num).toInt() == saved);
          _selSubId = valid ? saved : (list.isNotEmpty ? (list.first['id'] as num).toInt() : null);
        });
        if (_selSubId != null) await sp.setInt(_spKey, _selSubId!);
      }
    } catch (_) {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  void initState() {
    super.initState();
    _loadSims();
  }

  @override
  Widget build(BuildContext context) {
    final fg = Theme.of(context).colorScheme.onSurface;
    final simLabel = _sims.isEmpty
        ? (_loading ? '读取 SIM 卡中…' : '未检测到 SIM 卡')
        : (_sims.firstWhere((s) => (s['id'] as num).toInt() == _selSubId, orElse: () => _sims.first)['label'] ?? '');
    return ListTile(
      leading: const Icon(Icons.sim_card_outlined, color: kSeed),
      title: Text('当前号码', style: TextStyle(fontSize: 15, color: fg)),
      subtitle: Text(simLabel, style: const TextStyle(fontSize: 12, color: Colors.grey)),
      onTap: () async {
        if (_sims.isEmpty) { await _loadSims(); if (!mounted) return; }
        if (_sims.isEmpty) return;
        final picked = await showDialog<int>(
          context: context,
          builder: (_) => AlertDialog(
            title: const Text('选择 SIM 卡'),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final s in _sims)
                  RadioListTile<int>(
                    value: (s['id'] as num).toInt(),
                    groupValue: _selSubId,
                    title: Text(s['label'] ?? ''),
                    onChanged: (v) => Navigator.pop(context, v),
                  ),
              ],
            ),
          ),
        );
        if (picked != null && mounted) {
          setState(() => _selSubId = picked);
          final sp = await SharedPreferences.getInstance();
          await sp.setInt(_spKey, picked);
        }
      },
    );
  }
}

// 项目入口：右侧箭头左侧展示当前激活项目名（否则不知道当前是哪个项目）。
class _ProjectTile extends StatefulWidget {
  const _ProjectTile({required this.onOpenProjects, required this.chat});
  final VoidCallback onOpenProjects;
  final DevicePageState? Function() chat;
  @override
  State<_ProjectTile> createState() => _ProjectTileState();
}

class _ProjectTileState extends State<_ProjectTile> {
  String _cur = '';

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final st = widget.chat();
    if (st == null) return;
    try {
      final name = await st.currentProjectName();
      if (mounted) setState(() => _cur = name);
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    final fg = Theme.of(context).colorScheme.onSurface;
    return ListTile(
      leading: const Icon(Icons.folder_outlined, color: kSeed),
      title: Text('项目', style: TextStyle(fontSize: 15, color: fg)),
      subtitle: Text('查看/切换当前项目', style: TextStyle(fontSize: 12, color: Colors.grey.shade500)),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (_cur.isNotEmpty)
            Flexible(
              child: Text(_cur, overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 13, color: Colors.grey.shade600)),
            ),
          const SizedBox(width: 4),
          const Icon(Icons.chevron_right, color: Colors.grey),
        ],
      ),
      onTap: () { widget.onOpenProjects(); _load(); },
    );
  }
}

// 全部项目开关：开=会话列表列出所有项目的会话（持久化 sp，会话页读取）。
class _AllProjectsTile extends StatefulWidget {
  const _AllProjectsTile({this.onSessionsChanged});
  final VoidCallback? onSessionsChanged;
  @override
  State<_AllProjectsTile> createState() => _AllProjectsTileState();
}

class _AllProjectsTileState extends State<_AllProjectsTile> {
  bool _all = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final sp = await SharedPreferences.getInstance();
    if (mounted) setState(() => _all = sp.getBool('session_all_projects') ?? false);
  }

  @override
  Widget build(BuildContext context) {
    final fg = Theme.of(context).colorScheme.onSurface;
    return ListTile(
      leading: const Icon(Icons.apps_outlined, color: kSeed),
      title: Text('全部项目', style: TextStyle(fontSize: 15, color: fg)),
      subtitle: Text('开启后会话列表显示所有项目的会话', style: TextStyle(fontSize: 12, color: Colors.grey.shade500)),
      trailing: Transform.scale(
        scale: 0.8,
        child: Switch(
          value: _all,
          activeColor: kSeed,
          onChanged: (on) async {
            setState(() => _all = on);
            final sp = await SharedPreferences.getInstance();
            await sp.setBool('session_all_projects', on);
            widget.onSessionsChanged?.call();
          },
        ),
      ),
    );
  }
}

class _ThemeTile extends StatelessWidget {
  const _ThemeTile();

  @override
  Widget build(BuildContext context) {
    final fg = Theme.of(context).colorScheme.onSurface;
    return ListTile(
      leading: Icon(Icons.palette_outlined, color: kSeed),
      title: Text('主题', style: TextStyle(fontSize: 15, color: fg)),
      subtitle: Text('亮色 / 暗色 / 跟随系统', style: TextStyle(fontSize: 12, color: Colors.grey.shade500)),
      trailing: ValueListenableBuilder<ThemeMode>(
        valueListenable: themeModeNotifier,
        builder: (_, mode, __) => Text(_label(mode), style: TextStyle(fontSize: 13, color: Colors.grey.shade600)),
      ),
      onTap: () => _pick(context),
    );
  }

  String _label(ThemeMode m) {
    switch (m) {
      case ThemeMode.light: return '亮色';
      case ThemeMode.dark: return '暗色';
      case ThemeMode.system: return '跟随系统';
    }
  }

  Future<void> _pick(BuildContext context) async {
    final cur = themeModeNotifier.value;
    final sel = await showModalBottomSheet<ThemeMode>(
      context: context,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final m in const [ThemeMode.light, ThemeMode.dark, ThemeMode.system])
              RadioListTile<ThemeMode>(
                value: m,
                groupValue: cur,
                activeColor: kSeed,
                title: Text(_label(m)),
                onChanged: (v) => Navigator.of(ctx).pop(v),
              ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
    if (sel != null) await setThemeMode(sel);
  }
}

class _MutedTile extends StatefulWidget {
  const _MutedTile({required this.chat});
  final DevicePageState? Function() chat;
  @override
  State<_MutedTile> createState() => _MutedTileState();
}

class _MutedTileState extends State<_MutedTile> {
  @override
  Widget build(BuildContext context) {
    final muted = widget.chat()?.globalMutedState() ?? false;
    final fg = Theme.of(context).colorScheme.onSurface;
    return ListTile(
      leading: Icon(Icons.volume_up, color: kSeed),
      title: Text('语音播报', style: TextStyle(fontSize: 15, color: fg)),
      subtitle: Text('全局默认；聊天页可单独覆盖', style: TextStyle(fontSize: 12, color: Colors.grey.shade500)),
      trailing: Transform.scale(
        scale: 0.8,
        child: Switch(
          value: !muted,
          activeColor: kSeed,
          onChanged: (on) {
            widget.chat()?.setGlobalMuted(!on);
            setState(() {});
          },
        ),
      ),
    );
  }
}
