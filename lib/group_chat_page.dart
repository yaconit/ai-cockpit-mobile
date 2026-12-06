import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';

import 'agent_api.dart';
import 'chat_area.dart';
import 'chat_input.dart';
import 'chat_item.dart';
import 'conn_diag.dart';
import 'device_bubbles.dart';
import 'iot_device_client.dart';
import 'main.dart';
import 'theme_colors.dart';

enum _GPick { camera, gallery, video }

bool _isVideoPath(String p) {
  final s = p.toLowerCase();
  return s.endsWith('.mp4') || s.endsWith('.mov') || s.endsWith('.webm') || s.endsWith('.mkv') || s.endsWith('.avi');
}

/// 群聊天页：复用常驻连接（DevicePageState.publicClient）。进页面订阅群 + 拉历史，
/// 监听 client.changes 刷新 groupItems，输入框发 group_text，退出退订。
class GroupChatPage extends StatefulWidget {
  const GroupChatPage({super.key, required this.group, required this.host});
  final GroupInfo group;
  // 提供常驻聊天页 state（连接层）。null = 未就绪。
  final DevicePageState? Function() host;

  @override
  State<GroupChatPage> createState() => _GroupChatPageState();
}

class _GroupChatPageState extends State<GroupChatPage> {
  final TextEditingController _text = TextEditingController();
  StreamSubscription? _sub;
  IotDeviceClient? _client;
  int _gid = 0;
  // 语音 PTT 状态机（复用单聊口径）。
  Timer? _pressTimer;
  bool _pressIsLong = false;
  bool _pttActive = false;
  bool _pttCancel = false;
  double _pttDownY = 0;

  final Map<String, AgentInfo> _agentById = {};

  @override
  void initState() {
    super.initState();
    _gid = int.tryParse(widget.group.id) ?? 0;
    _loadAgents();
    _setup();
  }

  // 拉员工列表建 senderId→头像映射（群头像用）。
  Future<void> _loadAgents() async {
    final api = widget.host()?.publicApi();
    if (api == null || !api.configured) return;
    try {
      final list = await api.listAgents();
      for (final a in list) {
        _agentById[a.id] = a;
      }
      if (mounted) setState(() {});
    } catch (_) {}
  }

  // 群气泡头像：按 senderId 查员工头像，查不到用 senderName 首字占位。
  Widget _avatarFor(ChatItem it) {
    final a = _agentById[it.senderId];
    final host = widget.host();
    if (a != null && host != null) {
      final c = host.publicClient;
      final url = resolveAvatarUrl(a.avatar, c?.host ?? '', c?.port);
      return buildAgentAvatar(a, 36, kSeed, url);
    }
    final ch = it.senderName.isNotEmpty ? it.senderName.characters.first : '?';
    return Container(
      width: 36, height: 36,
      alignment: Alignment.center,
      decoration: BoxDecoration(color: kSeed.withValues(alpha: 0.15), shape: BoxShape.circle),
      child: Text(ch, style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: kSeed)),
    );
  }

  void _setup() {
    final c = widget.host()?.publicClient;
    _client = c;
    if (c == null) return;
    _sub = c.changes.listen((_) {
      if (mounted) setState(() {});
    });
    if (_gid != 0) {
      c.subscribeGroup(_gid);
      _loadHistory();
    }
  }

  Future<void> _loadHistory() async {
    final api = widget.host()?.publicApi();
    final c = _client;
    if (api == null || c == null || !api.configured || _gid == 0) return;
    try {
      final rows = await api.groupHistory(_gid);
      final list = <ChatItem>[];
      for (final r in rows) {
        final content = (r['content'] ?? '').toString();
        if (content.isEmpty) continue;
        final senderType = (r['senderType'] ?? '').toString();
        final it = ChatItem.text(content, isUser: senderType == 'user');
        it.seq = (r['seq'] as num?)?.toInt() ?? -1;
        it.senderName = (r['senderName'] ?? '').toString();
        it.senderId = (r['senderId'] ?? '').toString();
        list.add(it);
      }
      // 历史填进 groupItems（保留已收到的实时帧 seq 去重）。
      final existing = c.groupItems.where((e) => list.every((s) => s.seq != e.seq)).toList();
      c.groupItems
        ..clear()
        ..addAll(list)
        ..addAll(existing);
      if (mounted) setState(() {});
    } catch (_) {}
  }

  void _send() {
    final t = _text.text.trim();
    if (t.isEmpty) return;
    final c = _client;
    if (c == null || !c.online) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('连接未就绪')));
      return;
    }
    c.sendGroupText(_gid, t);
    _text.clear();
    setState(() {});
  }

  void _snack(String m) {
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(m)));
  }

  // 群语音 PTT（复用单聊状态机）：短按切连续会话，长按录音上行（网关按 cur_group 归属）。
  Widget _groupVoiceButton() {
    final c = _client;
    final recording = _pttActive;
    final continuous = c?.sessionActive ?? false;
    final pal = ThemePalette.of(context);
    final String label;
    final Color bg;
    final Color fg;
    if (recording && _pttCancel) {
      label = '松开 取消'; bg = const Color(0xFFE5484D); fg = Colors.white;
    } else if (recording) {
      label = '聆听中…'; bg = kSeed; fg = Colors.white;
    } else if (continuous) {
      label = '连续对话中点击退出'; bg = kSeed; fg = Colors.white;
    } else {
      label = '点击连续对话或按住说话'; bg = pal.chipBg; fg = pal.text;
    }
    void up() {
      _pressTimer?.cancel();
      if (_pressIsLong) {
        if (_pttActive) {
          final cancel = _pttCancel;
          _pttCancel = false;
          setState(() => _pttActive = false);
          if (cancel) { c?.cancelManualTalk(); } else { c?.endManualTalk(); }
        }
      } else {
        if (c == null) return;
        if (c.sessionActive) { c.stopSession(); } else { c.startTalk(); }
      }
    }
    return Listener(
      onPointerDown: (e) {
        _pttDownY = e.position.dy;
        _pressIsLong = false;
        _pttCancel = false;
        _pressTimer?.cancel();
        _pressTimer = Timer(const Duration(milliseconds: 400), () {
          _pressIsLong = true;
          if (!(c?.sessionActive ?? false)) {
            setState(() => _pttActive = true);
            c?.beginManualTalk();
          }
        });
      },
      onPointerMove: (e) {
        if (!_pttActive) return;
        final cancel = (e.position.dy - _pttDownY) < -80;
        if (cancel != _pttCancel) setState(() => _pttCancel = cancel);
      },
      onPointerUp: (_) => up(),
      onPointerCancel: (_) => up(),
      child: Container(
        width: double.infinity,
        height: 44,
        alignment: Alignment.center,
        decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(24)),
        child: Text(label, style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: fg)),
      ),
    );
  }

  // 群发图/视频：选相册/拍照/视频 → sendGroupImage / sendGroupVideo（后端按 cur_group 归属）。
  // 附件菜单横向项：图标在上、文字在下，点击 pop 对应选项。
  Widget _gAction(BuildContext ctx, IconData icon, String label, _GPick pick) {
    return InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: () => Navigator.of(ctx).pop(pick),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 10),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 30, color: kSeed),
            const SizedBox(height: 8),
            Text(label, style: const TextStyle(fontSize: 13)),
          ],
        ),
      ),
    );
  }

  Future<void> _takePhoto() async {
    final c = _client;
    if (c == null || !c.online) { _snack('连接未就绪'); return; }
    final pick = await showModalBottomSheet<_GPick>(
      context: context,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 18, 12, 18),
          child: Row(
            children: [
              Expanded(child: _gAction(ctx, Icons.photo_camera, '拍照', _GPick.camera)),
              Expanded(child: _gAction(ctx, Icons.photo_library, '从相册选择', _GPick.gallery)),
              Expanded(child: _gAction(ctx, Icons.movie_outlined, '选择视频', _GPick.video)),
            ],
          ),
        ),
      ),
    );
    if (pick == null) return;
    final picker = ImagePicker();
    if (pick == _GPick.video) {
      XFile? v;
      try {
        v = await picker.pickVideo(source: ImageSource.gallery);
      } catch (_) {
        final r = await picker.retrieveLostData();
        if (r.file != null && _isVideoPath(r.file!.path)) v = r.file;
      }
      if (v == null) return;
      _snack('视频上传中…');
      final err = await c.sendGroupVideo(v.path);
      if (err != null) _snack(err);
      if (mounted) setState(() {});
      return;
    }
    XFile? x;
    try {
      x = await picker.pickImage(
          source: pick == _GPick.camera ? ImageSource.camera : ImageSource.gallery,
          imageQuality: 80, maxWidth: 1280);
    } catch (_) {
      final r = await picker.retrieveLostData();
      x = r.file;
    }
    if (x == null) return;
    final err = await c.sendGroupImage(await x.readAsBytes());
    if (err != null) _snack(err);
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _sub?.cancel();
    _client?.unsubscribeGroup();
    _text.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = _client;
    final items = c?.groupItems ?? const <ChatItem>[];
    return Scaffold(
      backgroundColor: ThemePalette.of(context).scaffoldBg,
      appBar: AppBar(
        backgroundColor: Theme.of(context).colorScheme.surface,
        foregroundColor: Theme.of(context).colorScheme.onSurface,
        elevation: 0,
        title: Text(widget.group.name, style: const TextStyle(fontWeight: FontWeight.w600)),
      ),
      body: c == null
          ? const Center(child: CircularProgressIndicator(color: kSeed))
          : Column(
              children: [
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(16, 16, 16, 12),
                    child: ChatArea(
                      items: items,
                      emptyHint: '暂无群消息',
                      seed: kSeed,
                      onTapVideo: (_) {},
                      onTapImage: (_) {},
                      onTapAudio: (_) {},
                      mediaUrl: (p) => c.mediaUrl(p),
                      askAI: (_) {},
                      avatarBuilder: _avatarFor,
                    ),
                  ),
                ),
                Container(
                  width: double.infinity,
                  decoration: BoxDecoration(
                    color: ThemePalette.of(context).surface,
                    border: Border(top: BorderSide(color: ThemePalette.of(context).divider)),
                  ),
                  padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
                  child: SafeArea(
                    top: false,
                    child: ChatInputBar(
                      controller: _text,
                      onSend: _send,
                      onPhoto: _takePhoto,
                      voicePttButton: _groupVoiceButton(),
                    ),
                  ),
                ),
              ],
            ),
    );
  }
}
