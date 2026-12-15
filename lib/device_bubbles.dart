import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'package:cached_network_image/cached_network_image.dart';

import 'agent_api.dart';
import 'conn_diag.dart';

// 头像 URL 解析：库里 avatar 可能是 http URL，若 host 是本地回环则改写为当前连接 host:port。
String? resolveAvatarUrl(String? raw, String host, int? port) {
  final s = raw?.trim();
  if (s == null || s.isEmpty) return null;
  final u = Uri.tryParse(s);
  if (u != null && (u.scheme == 'http' || u.scheme == 'https')) {
    final h = u.host.toLowerCase();
    if (h == '127.0.0.1' || h == 'localhost' || h == '0.0.0.0') {
      if (host.isNotEmpty) {
        return u.replace(host: host, port: port ?? u.port).toString();
      }
    }
  }
  return s;
}

// 头像：avatar 可能是图片 URL/base64（过 validAvatar）/emoji 文本/昵称首字占位。口径同 web。
Widget buildAgentAvatar(AgentInfo a, double size, Color seed, String? resolvedUrl) {
  final url = validAvatar(resolvedUrl);
  if (url != null) {
    return ClipOval(
      child: CachedNetworkImage(
        imageUrl: url,
        width: size,
        height: size,
        fit: BoxFit.cover,
        placeholder: (_, __) => Container(width: size, height: size, color: Colors.grey.shade200),
        errorWidget: (_, __, ___) => _avatarFallback(a, size, seed),
      ),
    );
  }
  if (a.avatar.trim().isNotEmpty) {
    return Container(
      width: size, height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(color: seed.withValues(alpha: 0.12), shape: BoxShape.circle),
      child: Text(a.avatar.trim(), style: TextStyle(fontSize: size * 0.5)),
    );
  }
  return _avatarFallback(a, size, seed);
}

Widget _avatarFallback(AgentInfo a, double size, Color seed) {
  final ch = a.name.isNotEmpty ? a.name.characters.first : (a.id.isNotEmpty ? a.id.characters.first : '?');
  return Container(
    width: size, height: size,
    alignment: Alignment.center,
    decoration: BoxDecoration(color: seed.withValues(alpha: 0.15), shape: BoxShape.circle),
    child: Text(ch, style: TextStyle(fontSize: size * 0.42, fontWeight: FontWeight.w700, color: seed)),
  );
}

// 未连接引导页：connecting 态 + paired（是否曾配过）+ onScan/onRetry 回调 + logLines（诊断日志）+ seed（从 main 拆出，main 超 800 行）。
class DisconnectedGuide extends StatefulWidget {
  const DisconnectedGuide({super.key, required this.seed, required this.connecting, required this.paired, required this.onScan, required this.onRetry, this.log});
  final Color seed;
  final bool connecting;
  final bool paired;
  final VoidCallback onScan;
  final Future<void> Function() onRetry;
  final ConnLog? log;

  @override
  State<DisconnectedGuide> createState() => _DisconnectedGuideState();
}

class _DisconnectedGuideState extends State<DisconnectedGuide> {
  bool _showLog = true; // 默认展开，主公截图定位用
  Timer? _refresh;

  @override
  void initState() {
    super.initState();
    // 连接过程日志持续涨，每秒刷新保证截图时是最新。
    _refresh = Timer.periodic(const Duration(seconds: 1), (_) { if (mounted) setState(() {}); });
  }

  @override
  void dispose() {
    _refresh?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final seed = widget.seed;
    final connecting = widget.connecting;
    final paired = widget.paired;
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Container(
              width: 120,
              height: 120,
              decoration: BoxDecoration(
                color: seed.withValues(alpha: 0.12),
                shape: BoxShape.circle,
              ),
              child: Icon(paired ? Icons.link : Icons.qr_code_scanner, size: 64, color: _seedConst),
            ),
            const SizedBox(height: 28),
            Text(
              connecting
                  ? '正在连接网关…'
                  : (paired ? '已绑定，连接失败' : '尚未绑定设备'),
              style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w700, color: Color(0xFF1F2937)),
            ),
            const SizedBox(height: 10),
            Text(
              connecting
                  ? '请稍候'
                  : (paired
                      ? '已保存配网凭证，当前连不上网关。\n检查网关是否在线/网络是否就绪，点下方重试。'
                      : '在电脑端「添加设备 → 手机配网」生成二维码，\n点下方按钮扫码即可自动连接'),
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 14, color: Colors.grey.shade600, height: 1.6),
            ),
            const SizedBox(height: 36),
            if (paired)
              FilledButton.icon(
                onPressed: connecting ? null : widget.onRetry,
                icon: const Icon(Icons.refresh),
                label: Text(connecting ? '连接中…' : '重试连接'),
                style: FilledButton.styleFrom(
                  backgroundColor: seed,
                  padding: const EdgeInsets.symmetric(horizontal: 36, vertical: 16),
                  textStyle: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
                ),
              )
            else
              FilledButton.icon(
                onPressed: connecting ? null : widget.onScan,
                icon: const Icon(Icons.qr_code_scanner),
                label: Text(connecting ? '连接中…' : '扫码绑定'),
                style: FilledButton.styleFrom(
                  backgroundColor: seed,
                  padding: const EdgeInsets.symmetric(horizontal: 36, vertical: 16),
                  textStyle: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
                ),
              ),
            if (paired) ...[
              const SizedBox(height: 16),
              TextButton.icon(
                onPressed: connecting ? null : widget.onScan,
                icon: const Icon(Icons.qr_code_scanner, size: 18),
                label: const Text('重新扫码配网'),
                style: TextButton.styleFrom(foregroundColor: Colors.grey.shade600),
              ),
            ],
            if (!kReleaseMode && (widget.log?.lines.isNotEmpty ?? false)) ...[
              const SizedBox(height: 20),
              TextButton.icon(
                onPressed: () => setState(() => _showLog = !_showLog),
                icon: Icon(_showLog ? Icons.expand_less : Icons.expand_more, size: 18),
                label: Text(_showLog ? '收起诊断日志' : '查看诊断日志'),
                style: TextButton.styleFrom(foregroundColor: Colors.grey.shade600),
              ),
              if (_showLog)
                Container(
                  width: double.infinity,
                  constraints: const BoxConstraints(maxHeight: 260),
                  margin: const EdgeInsets.only(top: 8),
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: const Color(0xFFF3F4F6),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: SingleChildScrollView(
                    child: SelectableText(
                      widget.log!.recent(30).join('\n'),
                      style: const TextStyle(fontFamily: 'monospace', fontSize: 11, height: 1.4, color: Color(0xFF374151)),
                    ),
                  ),
                ),
            ],
          ],
        ),
      ),
    );
  }
}

const Color _seedConst = Color(0xFF4F46E5);

// AppBar 员工卡片：online 即渲染。_agent==null 时显占位（默认头像 + 未选择文案），
// 点击走选员工入口（避免未绑 route 时无卡片→无入口选员工的死锁）。
Widget buildAgentTitleCard(BuildContext context, AgentInfo? agent, VoidCallback onTap, Widget Function(AgentInfo) avatarBuilder, {String statusText = '', Color statusColor = Colors.white, String badge = '', String projectName = ''}) {
  final onSurf = Theme.of(context).colorScheme.onSurface;
  return InkWell(
    onTap: onTap,
    borderRadius: BorderRadius.circular(10),
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
      child: Row(
        children: [
          if (badge.isNotEmpty) ...[
            Container(
              margin: const EdgeInsets.only(right: 6),
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
              decoration: BoxDecoration(color: onSurf.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(4)),
              child: Text(badge, style: TextStyle(fontSize: 12, color: onSurf)),
            ),
          ],
          // 头像（状态不再叠头像角标，改到文字区）。
          agent != null
              ? avatarBuilder(agent)
              : Container(
                  width: 36, height: 36,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(color: onSurf.withValues(alpha: 0.12), shape: BoxShape.circle),
                  child: Icon(Icons.person_add_alt, size: 18, color: onSurf),
                ),
          const SizedBox(width: 10),
          Flexible(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Flexible(
                      child: Text(
                        agent != null
                            ? (agent.name.isNotEmpty ? agent.name : agent.id)
                            : '未选择员工，点击选择',
                        style: TextStyle(fontWeight: FontWeight.w700, fontSize: 15, color: onSurf),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    if (agent != null && projectName.isNotEmpty) ...[
                      const SizedBox(width: 6),
                      Flexible(
                        child: Text(
                          '· $projectName',
                          style: TextStyle(fontWeight: FontWeight.w500, fontSize: 13, color: onSurf.withValues(alpha: 0.6)),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ],
                    if (agent != null && statusText.isNotEmpty) ...[
                      const SizedBox(width: 6),
                      Container(width: 8, height: 8, decoration: BoxDecoration(color: statusColor, shape: BoxShape.circle)),
                      const SizedBox(width: 5),
                      Text(statusText, style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: statusColor)),
                    ],
                  ],
                ),
                if (agent != null && (agent.roleName.isNotEmpty || projectName.isNotEmpty))
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: Text(
                      [agent.roleName, projectName].where((s) => s.isNotEmpty).join(' · '),
                      style: TextStyle(fontSize: 11, color: onSurf.withValues(alpha: 0.7)),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    ),
  );
}

