import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'conn_diag.dart';
import 'gateway_profiles.dart';
import 'main.dart';
import 'theme_mode.dart';

/// 设置页：扫码绑定 / 隧道管理 / 语音播报静音。连接相关动作走聊天页（连接层）上下文。
class SettingsPage extends StatelessWidget {
  const SettingsPage({super.key, required this.chat});
  // 提供常驻聊天页 state（连接层）。null = 尚未就绪。
  final DevicePageState? Function() chat;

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
          _GatewayTile(chat: chat),
          _tile(context, Icons.hub_outlined, '隧道管理', '查看/重连外网隧道', () => chat()?.openTunnel()),
          _MutedTile(chat: chat),
          _FabTile(chat: chat),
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

// 项目入口已删（会话页顶部项目名可直接跳转切换项目页）。

// 切换网关：列出已保存的多台网关，点选写回当前生效凭证并重连（同一时刻只连一台）。
class _GatewayTile extends StatefulWidget {
  const _GatewayTile({required this.chat});
  final DevicePageState? Function() chat;
  @override
  State<_GatewayTile> createState() => _GatewayTileState();
}

class _GatewayTileState extends State<_GatewayTile> {
  List<GatewayProfile> _list = const [];
  String _curKey = '';
  bool _loaded = false;

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  Future<void> _refresh() async {
    var list = await GatewayProfiles().load();
    final sp = await SharedPreferences.getInstance();
    final stor = const FlutterSecureStorage(aOptions: AndroidOptions(encryptedSharedPreferences: true));
    String tgw = '';
    try { tgw = await stor.read(key: 'ckmob_self_gateway_addr') ?? ''; } catch (_) {}
    final curHost = sp.getString('host') ?? '';
    final curPort = sp.getString('port') ?? '';
    // 当前匹配键与档案 key 同口径：优先 host:port。
    final cur = curHost.isNotEmpty ? '$curHost:$curPort' : (sp.getString('id') ?? '');
    // 兑底：档案库为空但当前已配好网关（启动补录可能未跑完），当场快照补录一份，不致「无可切换」。
    if (list.isEmpty && curHost.isNotEmpty && (sp.getString('token') ?? '').isNotEmpty) {
      try {
        final prof = await captureActiveProfile();
        await GatewayProfiles().upsert(prof);
        list = await GatewayProfiles().load();
      } catch (_) {}
    }
    // 一次性清理旧格式孤儿：早期以 deviceId(手机名) 为 key 存的那条（新口径下不会再命中），删掉避免重复显示。
    if (list.any((e) => e.deviceId.isNotEmpty && e.key == e.deviceId)) {
      final gp = GatewayProfiles();
      for (final e in list.where((e) => e.deviceId.isNotEmpty && e.key == e.deviceId).toList()) {
        await gp.remove(e.key);
      }
      list = await gp.load();
    }
    if (!mounted) return;
    setState(() {
      _list = list;
      _curKey = cur;
      _loaded = true;
    });
  }

  String _sub() {
    if (!_loaded) return '加载中…';
    if (_list.isEmpty) return '还没有第二台，扫码配网后自动记录';
    final hit = _list.where((e) => e.key == _curKey).toList();
    return hit.isEmpty ? '当前：未匹配到档案' : '当前：${hit.first.label}（共 ${_list.length} 台）';
  }

  Future<void> _pick() async {
    await _refresh(); // 每次点开都重读，防显示 initState 时的旧缓存列表。
    if (_list.isEmpty) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('还没有已保存的网关，先扫配网码')));
      return;
    }
    var items = List<GatewayProfile>.from(_list);
    String? editingKey; // 当前正在改备注的档案 key（null=无）
    final nameCtl = TextEditingController();
    final sel = await showModalBottomSheet<GatewayProfile>(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheet) => SafeArea(
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Padding(
                  padding: EdgeInsets.fromLTRB(20, 16, 20, 8),
                  child: Text('切换网关', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
                ),
                for (final p in items)
                  ListTile(
                    leading: Icon(p.key == _curKey ? Icons.check_circle : Icons.hub_outlined,
                        color: p.key == _curKey ? kSeed : Colors.grey),
                    title: editingKey == p.key
                        ? TextField(
                            controller: nameCtl,
                            autofocus: true,
                            maxLength: 24,
                            decoration: const InputDecoration(hintText: '网关备注，如 家里电脑'),
                          )
                        : Text(p.label),
                    subtitle: Text(p.hasTunnel ? '外网隧道' : '局域网'),
                    trailing: editingKey == p.key
                        ? Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              IconButton(
                                icon: const Icon(Icons.check, color: kSeed),
                                onPressed: () async {
                                  final name = nameCtl.text.trim();
                                  editingKey = null;
                                  if (name.isNotEmpty) {
                                    p.label = name;
                                    await GatewayProfiles().upsert(p);
                                  }
                                  if (!ctx.mounted) return;
                                  setSheet(() {});
                                },
                              ),
                              IconButton(
                                icon: const Icon(Icons.close, color: Colors.grey),
                                onPressed: () { editingKey = null; if (ctx.mounted) setSheet(() {}); },
                              ),
                            ],
                          )
                        : Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              IconButton(
                                icon: const Icon(Icons.edit_outlined, color: Colors.grey),
                                onPressed: () {
                                  editingKey = p.key;
                                  nameCtl.text = p.label;
                                  if (ctx.mounted) setSheet(() {});
                                },
                              ),
                              IconButton(
                                icon: const Icon(Icons.delete_outline, color: Colors.grey),
                                onPressed: () async {
                                  await GatewayProfiles().remove(p.key);
                                  if (!ctx.mounted) return;
                                  items = items.where((e) => e.key != p.key).toList();
                                  setSheet(() {});
                                },
                              ),
                            ],
                          ),
                    onTap: editingKey == p.key ? null : () => Navigator.pop(ctx, p),
                  ),
                const SizedBox(height: 8),
              ],
            ),
          ),
        ),
      ),
    );
    nameCtl.dispose();
    await _refresh();
    if (sel == null || !mounted) return;
    final chatState = widget.chat();
    if (chatState == null) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('切换失败：连接层未就绪')));
      return;
    }
    await chatState.switchGateway(sel);
    await _refresh();
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('已切到 ${sel.label}')));
  }

  @override
  Widget build(BuildContext context) {
    final fg = Theme.of(context).colorScheme.onSurface;
    return ListTile(
      leading: const Icon(Icons.swap_horiz, color: kSeed),
      title: Text('切换网关', style: TextStyle(fontSize: 15, color: fg)),
      subtitle: Text(_sub(), style: TextStyle(fontSize: 12, color: Colors.grey.shade500)),
      trailing: const Icon(Icons.chevron_right, color: Colors.grey),
      onTap: _pick,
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

class _FabTile extends StatefulWidget {
  const _FabTile({required this.chat});
  final DevicePageState? Function() chat;
  @override
  State<_FabTile> createState() => _FabTileState();
}

class _FabTileState extends State<_FabTile> {
  static const _fab = MethodChannel('com.cockpit/cockpit/fab');
  bool _on = false;

  @override
  Widget build(BuildContext context) {
    final fg = Theme.of(context).colorScheme.onSurface;
    return ListTile(
      leading: Icon(Icons.touch_app, color: kSeed),
      title: Text('悬浮球', style: TextStyle(fontSize: 15, color: fg)),
      subtitle: Text('常驻悬浮按钮，点它唤回驾驶舱；拖到边缘可隐藏', style: TextStyle(fontSize: 12, color: Colors.grey.shade500)),
      trailing: Transform.scale(
        scale: 0.8,
        child: Switch(
          value: _on,
          activeColor: kSeed,
          onChanged: (on) async {
            if (on) {
              final ok = await _fab.invokeMethod<bool>('show') ?? false;
              if (!ok) return;
            } else {
              await _fab.invokeMethod<bool>('hide');
            }
            widget.chat()?.setFabOn(on);
            setState(() => _on = on);
          },
        ),
      ),
    );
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
