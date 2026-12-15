import 'package:flutter/material.dart';

import 'top_toast.dart';
import 'tunnel_session.dart';

/// 隧道管理页（去业务化，APP 零配置）：只读展示隧道启用状态 + 手动重连按钮。
/// 自配隧道凭证（controlUrl/authKey）由扫码预填，无手填入口、无 cockpit-site 绑定列表。
/// 「连接」由本页 pop {action:'connect'}，调用方（main）走 _connect。
class TunnelPairPage extends StatefulWidget {
  const TunnelPairPage({super.key, required this.session});
  final TunnelSession session;

  @override
  State<TunnelPairPage> createState() => _TunnelPairPageState();
}

class _TunnelPairPageState extends State<TunnelPairPage> {
  bool _loading = true;
  bool _selfHostEnabled = false;
  bool _tunnelUp = false;

  @override
  void initState() {
    super.initState();
    _loadSelfHost();
  }

  Future<void> _loadSelfHost() async {
    final (url, _) = await widget.session.auth.selfHostCreds();
    if (!mounted) return;
    setState(() {
      _selfHostEnabled = url.isNotEmpty;
      _tunnelUp = widget.session.p2p.isUp;
      _loading = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    const seed = Color(0xFF4F46E5);
    return Scaffold(
      appBar: AppBar(
        title: const Text('隧道管理'),
        actions: [
          IconButton(onPressed: _loadSelfHost, icon: const Icon(Icons.refresh)),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.only(top: 2, bottom: 12),
              children: [
                _statusCard(seed),
                const SizedBox(height: 8),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                  child: OutlinedButton.icon(
                    onPressed: () => Navigator.of(context).pop({'action': 'connect'}),
                    icon: const Icon(Icons.link),
                    label: Text(_tunnelUp ? '重新连接' : '连接'),
                    style: OutlinedButton.styleFrom(foregroundColor: seed),
                  ),
                ),
                if (_tunnelUp)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                    child: OutlinedButton.icon(
                      onPressed: _disconnectTunnel,
                      icon: const Icon(Icons.link_off),
                      label: const Text('断开'),
                      style: OutlinedButton.styleFrom(foregroundColor: const Color(0xFFDC2626)),
                    ),
                  ),
                if (_selfHostEnabled)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                    child: OutlinedButton.icon(
                      onPressed: _deleteTunnel,
                      icon: const Icon(Icons.delete_outline),
                      label: const Text('删除隧道'),
                      style: OutlinedButton.styleFrom(foregroundColor: const Color(0xFFDC2626)),
                    ),
                  ),
              ],
            ),
    );
  }

  // 断开：只停 tsnet 连接，保留自配凭证（下次可重新连接，不需重扫码）。
  Future<void> _disconnectTunnel() async {
    await widget.session.stopTunnel();
    if (!mounted) return;
    await _loadSelfHost();
    if (!mounted) return;
    showTopToast(context, '已断开隧道');
  }

  Future<void> _deleteTunnel() async {
    await widget.session.clearSelfHost();
    if (!mounted) return;
    await _loadSelfHost();
    if (!mounted) return;
    showTopToast(context, '已删除隧道');
  }

  // 自配隧道状态（只读）：展示隧道当前是否在线（已连接/未连接）。
  Widget _statusCard(Color seed) {
    final cs = Theme.of(context).colorScheme;
    final enabled = _tunnelUp;
    return Card(
      margin: const EdgeInsets.fromLTRB(16, 0, 16, 10),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
        child: Row(
          children: [
            Expanded(
              child: Text('隧道', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: cs.onSurface)),
            ),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
              decoration: BoxDecoration(
                color: (enabled ? Colors.green : cs.onSurfaceVariant).withValues(alpha: 0.15),
                borderRadius: BorderRadius.circular(6),
              ),
              child: Text(enabled ? '已连接' : '未连接', style: TextStyle(fontSize: 11, color: enabled ? Colors.green : cs.onSurfaceVariant)),
            ),
          ],
        ),
      ),
    );
  }
}
