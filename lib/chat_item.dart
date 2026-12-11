import 'dart:typed_data';

/// 聊天流条目：AI 文本/图片/音视频/文件气泡（左）或用户语音消息气泡（右，可点击本地回放）。
class ChatItem {
  final bool isText;
  final bool isUser;
  final bool isAudio;
  final bool isVideo;
  final bool isFile;
  String text;
  final Uint8List? image;
  final String imageUrl;
  final Uint8List? audio;
  final String audioMime;
  final String audioUrl;
  final String videoUrl;
  final String fileName;
  final String fileUrl;
  ChatItem.text(this.text, {this.isUser = false}) : isText = true, isAudio = false, isVideo = false, isFile = false, image = null, imageUrl = '', audio = null, audioMime = '', audioUrl = '', videoUrl = '', fileName = '', fileUrl = '';
  ChatItem.image(Uint8List bytes, {this.isUser = false}) : isText = false, isAudio = false, isVideo = false, isFile = false, text = '', image = bytes, imageUrl = '', audio = null, audioMime = '', audioUrl = '', videoUrl = '', fileName = '', fileUrl = '';
  ChatItem.imageUrl(String url, {this.isUser = false}) : isText = false, isAudio = false, isVideo = false, isFile = false, text = '', image = null, imageUrl = url, audio = null, audioMime = '', audioUrl = '', videoUrl = '', fileName = '', fileUrl = '';
  ChatItem.audio(Uint8List bytes, this.audioMime) : isText = false, isUser = false, isAudio = true, isVideo = false, isFile = false, text = '', image = null, imageUrl = '', audio = bytes, audioUrl = '', videoUrl = '', fileName = '', fileUrl = '';
  ChatItem.audioUrl(String url, {this.isUser = false}) : isText = false, isAudio = false, isVideo = false, isFile = false, text = '', image = null, imageUrl = '', audio = null, audioMime = '', audioUrl = url, videoUrl = '', fileName = '', fileUrl = '';
  ChatItem.video(this.videoUrl, {this.isUser = false}) : isText = false, isAudio = false, isVideo = true, isFile = false, text = '', image = null, imageUrl = '', audio = null, audioMime = '', audioUrl = '', fileName = '', fileUrl = '';
  ChatItem.fileUrl(this.fileName, this.fileUrl, {this.isUser = false}) : isText = false, isAudio = false, isVideo = false, isFile = true, text = '', image = null, imageUrl = '', audio = null, audioMime = '', audioUrl = '', videoUrl = '';
  // 语音气泡运行时播放态（仅 isAudio 有意义）：驱动 UI 切 play/pause 图标。
  bool playing = false;
  bool paused = false;
  // AI 文本气泡：按句切分（与 TTS 语音段一一对应）+ 当前朗读句下标（-1=无高亮）。
  final List<String> sentences = [];
  int highlight = -1;
  // 落库权威行 seq（JSONL 行号，与 /device/history row.seq 同源）：-1=未回填（实时流还没收到 row_id）。
  // 用于 loadHistory 按 seq 精确去重（根治实时气泡与 server 版重复）。
  int seq = -1;
  // 群聊发送者显示名（空=单聊/不显示）。群聊气泡上方标谁说的。
  String senderName = '';
  // 群聊发送者 id（查头像用，空=无）。
  String senderId = '';
  // 消息时间（epoch 毫秒，0=未知）：实时气泡取本地 DateTime.now()，历史取 server ts。
  int tsMs = 0;
  // 文本气泡本地朗读态（flutter_tts）：驱动播报按钮切图标。
  bool ttsPlaying = false;
}
