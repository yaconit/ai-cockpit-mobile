import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import 'conn_diag.dart';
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
          _tile(context, Icons.hub_outlined, '隧道管理', '查看/重连外网隧道', () => chat()?.openTunnel()),
          _MutedTile(chat: chat),
          const _PhoneSmsTile(),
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

// 打电话/发短信：绑定关系里无号码字段，号码手填；走系统 tel:/sms:（无需高危权限）。
class _PhoneSmsTile extends StatelessWidget {
  const _PhoneSmsTile();

  Future<String?> _askNumber(BuildContext context, String title) async {
    final ctl = TextEditingController();
    final fg = Theme.of(context).colorScheme.onSurface;
    final res = await showDialog<String>(
      context: context,
      builder: (_) => AlertDialog(
        title: Text(title, style: TextStyle(color: fg)),
        content: TextField(
          controller: ctl,
          keyboardType: TextInputType.phone,
          autofocus: true,
          decoration: const InputDecoration(labelText: '号码'),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('取消')),
          TextButton(onPressed: () => Navigator.pop(context, ctl.text.trim()), child: const Text('确定')),
        ],
      ),
    );
    return res;
  }

  Future<void> _launch(BuildContext context, Uri uri, String failMsg) async {
    final can = await canLaunchUrl(uri).catchError((_) => false);
    final ok = can && await launchUrl(uri, mode: LaunchMode.externalApplication).catchError((_) => false);
    if (!ok && context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(failMsg)));
    }
  }

  @override
  Widget build(BuildContext context) {
    final fg = Theme.of(context).colorScheme.onSurface;
    return Column(
      children: [
        ListTile(
          leading: const Icon(Icons.call, color: kSeed),
          title: Text('打电话', style: TextStyle(fontSize: 15, color: fg)),
          subtitle: const Text('拨号', style: TextStyle(fontSize: 12, color: Colors.grey)),
          onTap: () async {
            final n = await _askNumber(context, '打电话');
            if (n == null || n.isEmpty || !context.mounted) return;
            await _launch(context, Uri.parse('tel:$n'), '无法拨号');
          },
        ),
        ListTile(
          leading: const Icon(Icons.sms_outlined, color: kSeed),
          title: Text('发短信', style: TextStyle(fontSize: 15, color: fg)),
          subtitle: const Text('短信', style: TextStyle(fontSize: 12, color: Colors.grey)),
          onTap: () async {
            final n = await _askNumber(context, '发短信');
            if (n == null || n.isEmpty || !context.mounted) return;
            await _launch(context, Uri.parse('sms:$n'), '无法发短信');
          },
        ),
      ],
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
