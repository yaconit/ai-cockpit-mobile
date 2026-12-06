import 'package:flutter/material.dart';

import 'conn_diag.dart';
import 'main.dart';

/// 设置页：扫码绑定 / 隧道管理 / 语音播报静音。连接相关动作走聊天页（连接层）上下文。
class SettingsPage extends StatelessWidget {
  const SettingsPage({super.key, required this.chat});
  // 提供常驻聊天页 state（连接层）。null = 尚未就绪。
  final DevicePageState? Function() chat;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        backgroundColor: kSeed,
        foregroundColor: Colors.white,
        elevation: 0,
        title: const Text('设置', style: TextStyle(fontWeight: FontWeight.w600)),
      ),
      body: ListView(
        children: [
          _tile(context, Icons.qr_code_scanner, '扫码绑定', '扫描配网码连接网关', () => chat()?.openScan()),
          _tile(context, Icons.hub_outlined, '隧道管理', '查看/重连外网隧道', () => chat()?.openTunnel()),
          _MutedTile(chat: chat),
        ],
      ),
    );
  }

  Widget _tile(BuildContext context, IconData icon, String title, String sub, VoidCallback onTap) {
    return ListTile(
      leading: Icon(icon, color: kSeed),
      title: Text(title, style: const TextStyle(fontSize: 15, color: Color(0xFF1F2937))),
      subtitle: Text(sub, style: TextStyle(fontSize: 12, color: Colors.grey.shade500)),
      trailing: const Icon(Icons.chevron_right, color: Colors.grey),
      onTap: onTap,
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
    return ListTile(
      leading: Icon(Icons.volume_up, color: kSeed),
      title: const Text('语音播报', style: TextStyle(fontSize: 15, color: Color(0xFF1F2937))),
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
