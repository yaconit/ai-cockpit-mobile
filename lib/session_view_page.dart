import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';

import 'agent_api.dart';
import 'chat_area.dart';
import 'chat_item.dart';
import 'conn_diag.dart';
import 'theme_colors.dart';
import 'video_player_page.dart';

/// 定时/任务会话只读查看页：按 sessionId 拉历史渲染气泡，无输入栏（这类会话不可设为主会话、不可发消息）。
class SessionViewPage extends StatefulWidget {
  const SessionViewPage({super.key, required this.session, required this.api, this.agent});
  final RecentSession session;
  final AgentApi api;
  final AgentInfo? agent;

  @override
  State<SessionViewPage> createState() => _SessionViewPageState();
}

class _SessionViewPageState extends State<SessionViewPage> {
  final List<ChatItem> _items = <ChatItem>[];
  bool _loading = true;
  String _err = '';

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final rows = await widget.api.sessionHistory(widget.session.sessionId);
      final parsed = _parseRows(rows, widget.api);
      if (mounted) setState(() { _items..clear()..addAll(parsed); _loading = false; _err = ''; });
    } catch (e) {
      if (mounted) setState(() { _loading = false; _err = '加载失败：$e'; });
    }
  }

  @override
  Widget build(BuildContext context) {
    final pal = ThemePalette.of(context);
    final a = widget.agent;
    final title = widget.session.title.trim().isNotEmpty
        ? widget.session.title.trim()
        : (a?.name ?? (widget.session.isCron ? '定时会话' : '任务会话'));
    final label = widget.session.isCron ? '定时' : '任务';
    return Scaffold(
      backgroundColor: pal.scaffoldBg,
      appBar: AppBar(
        backgroundColor: pal.surface,
        foregroundColor: Theme.of(context).colorScheme.onSurface,
        elevation: 0,
        leading: IconButton(onPressed: () => Navigator.of(context).pop(), icon: const Icon(Icons.arrow_back)),
        title: Row(
          children: [
            Container(
              margin: const EdgeInsets.only(right: 6),
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
              decoration: BoxDecoration(color: pal.chipBg, borderRadius: BorderRadius.circular(4)),
              child: Text(label, style: TextStyle(fontSize: 12, color: pal.text)),
            ),
            Flexible(child: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600))),
          ],
        ),
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator(color: kSeed))
          : _err.isNotEmpty
              ? Center(child: Text(_err, style: TextStyle(color: Colors.grey.shade500)))
              : ChatArea(
                  items: _items,
                  emptyHint: '暂无消息',
                  seed: kSeed,
                  onTapVideo: _previewVideo,
                  onTapImage: _previewImage,
                  onTapAudio: (_) {},
                  mediaUrl: (p) => _vMediaUrl(widget.api, p),
                  askAI: (_) {},
                ),
    );
  }

  void _previewVideo(String url) {
    Navigator.of(context).push(MaterialPageRoute(
      fullscreenDialog: true,
      builder: (_) => VideoPlayerPage(url: url),
    ));
  }

  void _previewImage(Uint8List bytes) {
    Navigator.of(context).push(MaterialPageRoute(
      fullscreenDialog: true,
      builder: (ctx) => Scaffold(
        backgroundColor: Colors.black,
        body: GestureDetector(
          onTap: () => Navigator.of(ctx).pop(),
          child: InteractiveViewer(maxScale: 5, child: Center(child: Image.memory(bytes, fit: BoxFit.contain))),
        ),
      ),
    ));
  }
}

// ── 独立 rows→ChatItem 解析（与 IotHistory.loadHistory 解析口径一致，但只读、不去重合并）──
final RegExp _vImgMark = RegExp(r'\[\[IMG:(\d+)\]\]');
final RegExp _vMediaRe = RegExp(r'MEDIA:(.*)');
const Set<String> _vImgExt = {'png', 'jpg', 'jpeg', 'gif', 'webp', 'bmp'};
const Set<String> _vAudioExt = {'wav', 'mp3', 'm4a', 'aac', 'ogg', 'flac'};
const Set<String> _vVideoExt = {'mp4', 'mov', 'webm', 'mkv', 'avi'};

String _vMediaUrl(AgentApi api, String path) =>
    'http://${api.host}:${api.port}/device/media?path=${Uri.encodeComponent(path)}'
    '&id=${Uri.encodeComponent(api.deviceId)}&token=${Uri.encodeComponent(api.token)}';

List<ChatItem> _parseRows(List<Map<String, dynamic>> rows, AgentApi api) {
  final out = <ChatItem>[];
  for (final r in rows) {
    final role = (r['role'] ?? '').toString();
    if (role != 'user' && role != 'assistant') continue;
    final content = (r['content'] ?? '').toString();
    final isUser = role == 'user';
    final rseq = (r['seq'] as num?)?.toInt() ?? -1;
    final images = (r['images'] as List?)?.whereType<Map>().toList() ?? const [];
    if (images.isEmpty) {
      final cleaned = content.replaceAll(_vImgMark, '').trim();
      _vEmitText(cleaned, isUser, out, rseq, api);
      continue;
    }
    var last = 0;
    for (final m in _vImgMark.allMatches(content)) {
      final seg = content.substring(last, m.start).trim();
      _vEmitText(seg, isUser, out, rseq, api);
      last = m.end;
      final idx = int.tryParse(m.group(1) ?? '') ?? -1;
      if (idx < 0 || idx >= images.length) continue;
      final bytes = _vDecodeImgData((images[idx]['data'] ?? '').toString());
      if (bytes != null) out.add(ChatItem.image(bytes, isUser: isUser)..seq = rseq);
    }
    final tail = content.substring(last).replaceAll(_vImgMark, '').trim();
    _vEmitText(tail, isUser, out, rseq, api);
  }
  return out;
}

void _vEmitText(String seg, bool isUser, List<ChatItem> out, int seq, AgentApi api) {
  if (seg.isEmpty) return;
  final buf = <String>[];
  void flush() {
    if (buf.isEmpty) return;
    final t = buf.join('\n').trim();
    if (t.isNotEmpty) out.add(ChatItem.text(t, isUser: isUser)..seq = seq);
    buf.clear();
  }
  for (final line in seg.split('\n')) {
    final m = _vMediaRe.firstMatch(line);
    if (m == null) { buf.add(line); continue; }
    final before = line.substring(0, m.start).trim();
    if (before.isNotEmpty) buf.add(before);
    flush();
    final path = m.group(1)?.trim() ?? '';
    if (path.isEmpty) continue;
    final url = _vMediaUrl(api, path);
    switch (_vMediaKind(path)) {
      case 'img':
        out.add(ChatItem.imageUrl(url, isUser: isUser)..seq = seq);
      case 'audio':
        out.add(ChatItem.audioUrl(url, isUser: isUser)..seq = seq);
      case 'video':
        out.add(ChatItem.video(url)..seq = seq);
      default:
        out.add(ChatItem.fileUrl(_vFileName(path), url, isUser: isUser)..seq = seq);
    }
  }
  flush();
}

String _vMediaKind(String path) {
  final q = path.indexOf('?');
  final p = q >= 0 ? path.substring(0, q) : path;
  final ext = p.contains('.') ? p.substring(p.lastIndexOf('.') + 1).toLowerCase() : '';
  if (_vImgExt.contains(ext)) return 'img';
  if (_vAudioExt.contains(ext)) return 'audio';
  if (_vVideoExt.contains(ext)) return 'video';
  return 'none';
}

String _vFileName(String path) {
  final q = path.indexOf('?');
  final p = q >= 0 ? path.substring(0, q) : path;
  return p.contains('/') ? p.substring(p.lastIndexOf('/') + 1) : p;
}

Uint8List? _vDecodeImgData(String data) {
  try {
    return base64Decode(data);
  } catch (_) {
    return null;
  }
}
