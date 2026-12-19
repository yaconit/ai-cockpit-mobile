import 'dart:convert';
import 'dart:typed_data';

import 'chat_item.dart';

// 后端历史 rows → ChatItem 列表的单一解析口径（普通会话 loadHistory 与定时/任务/心跳只读页共用）。
// content 含 [[IMG:n]] 占位符（图片本体在 images 字段 base64）与字面 MEDIA:<本地路径> 行；
// mediaUrl 闭包把本地路径转成可访问 URL（各调用方按自己的网关/凭证拼）。

final RegExp _imgMark = RegExp(r'\[\[IMG:(\d+)\]\]');
final RegExp _mediaRe = RegExp(r'MEDIA:(.*)');
const Set<String> _imgExt = {'png', 'jpg', 'jpeg', 'gif', 'webp', 'bmp', 'svg'};
const Set<String> _audioExt = {'wav', 'mp3', 'm4a', 'aac', 'ogg', 'flac'};
const Set<String> _videoExt = {'mp4', 'mov', 'webm', 'mkv', 'avi'};

List<ChatItem> parseHistoryRows(
    List<Map<String, dynamic>> rows, String Function(String path) mediaUrl) {
  final out = <ChatItem>[];
  for (final r in rows) {
    final role = (r['role'] ?? '').toString();
    if (role != 'user' && role != 'assistant' && role != 'summary') continue;
    final content = (r['content'] ?? '').toString();
    final isUser = role == 'user';
    final rseq = (r['seq'] as num?)?.toInt() ?? -1;
    final rts = _parseTsMs(r['ts']);
    final images = (r['images'] as List?)?.whereType<Map>().toList() ?? const [];
    // 上下文压缩摘要（role=summary）：core 压缩后重写 JSONL 落一条 summary 行，PC 显「压缩摘要」标签。
    // 移动端渲染成一条带标识的左气泡，与 PC 对齐（之前只认 user/assistant 致 summary 被跳过看不到）。
    if (role == 'summary') {
      final cleaned = content.replaceAll(_imgMark, '').trim();
      if (cleaned.isNotEmpty) _emitText('【上下文压缩摘要】\n$cleaned', false, out, rseq, rts, mediaUrl);
      continue;
    }
    if (images.isEmpty) {
      final cleaned = content.replaceAll(_imgMark, '').trim();
      _emitText(cleaned, isUser, out, rseq, rts, mediaUrl);
      continue;
    }
    var last = 0;
    for (final m in _imgMark.allMatches(content)) {
      final seg = content.substring(last, m.start).trim();
      _emitText(seg, isUser, out, rseq, rts, mediaUrl);
      last = m.end;
      final idx = int.tryParse(m.group(1) ?? '') ?? -1;
      if (idx < 0 || idx >= images.length) continue;
      final bytes = _decodeImgData((images[idx]['data'] ?? '').toString());
      if (bytes != null) out.add(ChatItem.image(bytes, isUser: isUser)..seq = rseq..tsMs = rts);
    }
    final tail = content.substring(last).replaceAll(_imgMark, '').trim();
    _emitText(tail, isUser, out, rseq, rts, mediaUrl);
  }
  return out;
}

// server ts 可能是 RFC3339 字符串或 epoch 毫秒数字，统一转 epoch 毫秒（解析失败返回 0）。
int _parseTsMs(dynamic v) {
  if (v == null) return 0;
  if (v is num) return v.toInt();
  final s = v.toString();
  if (s.isEmpty) return 0;
  final n = int.tryParse(s);
  if (n != null) return n;
  return DateTime.tryParse(s)?.millisecondsSinceEpoch ?? 0;
}

void _emitText(String seg, bool isUser, List<ChatItem> out, int seq, int tsMs,
    String Function(String path) mediaUrl) {
  if (seg.isEmpty) return;
  final buf = <String>[];
  void flush() {
    if (buf.isEmpty) return;
    final t = buf.join('\n').trim();
    if (t.isNotEmpty) out.add(ChatItem.text(t, isUser: isUser)..seq = seq..tsMs = tsMs);
    buf.clear();
  }
  for (final line in seg.split('\n')) {
    final m = _mediaRe.firstMatch(line);
    if (m == null) {
      buf.add(line);
      continue;
    }
    final before = line.substring(0, m.start).trim();
    if (before.isNotEmpty) buf.add(before);
    flush();
    final path = m.group(1)?.trim() ?? '';
    if (path.isEmpty) continue;
    // 图片走 Image.network 按 url 缓存。给 url 拼消息行号 seq 作版本参：不同消息 url 不同（不串旧图），
    // 同一条消息 seq 稳定（不重复加载）。seq<0（未回填）退 tsMs 保证唯一。
    final v = seq >= 0 ? seq : tsMs;
    final vurl = '${mediaUrl(path)}&v=$v';
    switch (_mediaKind(path)) {
      case 'img':
        out.add(ChatItem.imageUrl(vurl, isUser: isUser)..seq = seq);
      case 'audio':
        out.add(ChatItem.audioUrl(vurl, isUser: isUser)..seq = seq);
      case 'video':
        out.add(ChatItem.video(vurl)..seq = seq);
      default:
        out.add(ChatItem.fileUrl(_fileName(path), vurl, isUser: isUser)..seq = seq);
    }
  }
  flush();
}

String _mediaKind(String path) {
  final q = path.indexOf('?');
  final p = q >= 0 ? path.substring(0, q) : path;
  final ext = p.contains('.') ? p.substring(p.lastIndexOf('.') + 1).toLowerCase() : '';
  if (_imgExt.contains(ext)) return 'img';
  if (_audioExt.contains(ext)) return 'audio';
  if (_videoExt.contains(ext)) return 'video';
  return 'none';
}

String _fileName(String path) {
  final q = path.indexOf('?');
  final p = q >= 0 ? path.substring(0, q) : path;
  final seg = p.split(RegExp(r'[\\/]')).last;
  return seg.isEmpty ? path : seg;
}

Uint8List? _decodeImgData(String data) {
  var s = data.trim();
  if (s.isEmpty) return null;
  final comma = s.indexOf('base64,');
  if (comma >= 0) s = s.substring(comma + 7);
  try {
    return base64Decode(s);
  } catch (_) {
    return null;
  }
}
