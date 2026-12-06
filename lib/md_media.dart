import 'package:flutter/material.dart';
import 'package:just_audio/just_audio.dart';
import 'package:video_player/video_player.dart';

import 'video_player_page.dart';

// 与 PC useStreamingDisplay.ts 同口径的音视频扩展名判定。
final RegExp audioExtRe = RegExp(r'\.(mp3|wav|ogg|oga|m4a|aac|flac|opus)(\?.*)?$', caseSensitive: false);
final RegExp videoExtRe = RegExp(r'\.(mp4|webm|ogv|ogg|mov|m4v|avi)(\?.*)?$', caseSensitive: false);

/// 内嵌音频播放器（对齐 PC <audio controls>）。controller 随 widget dispose，
/// 列表滚动/气泡销毁不泄漏。
class AudioEmbed extends StatefulWidget {
  const AudioEmbed({super.key, required this.url});
  final String url;

  @override
  State<AudioEmbed> createState() => _AudioEmbedState();
}

class _AudioEmbedState extends State<AudioEmbed> {
  final AudioPlayer _player = AudioPlayer();
  bool _ready = false;
  bool _error = false;

  @override
  void initState() {
    super.initState();
    // 播完 just_audio 进 completed、position 停在末尾，再点 play() 从末尾继续=不动（看似不复位）。
    // 监听 completed 即 seek 回 0，图标回 play、再点从头播。
    _player.processingStateStream.listen((s) {
      if (s == ProcessingState.completed) {
        // completed 时 playing 仍可能为 true，只 seek(0) 会从 0 继续播=自动重播。先 pause 停播再归零。
        _player.pause();
        _player.seek(Duration.zero);
      }
    });
    _player.setUrl(widget.url).then((_) {
      if (mounted) setState(() => _ready = true);
    }).catchError((_) {
      if (mounted) setState(() => _error = true);
      return null;
    });
  }

  @override
  void dispose() {
    _player.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_error) {
      return _mediaError('音频加载失败');
    }
    if (!_ready) {
      return const SizedBox(
        height: 48,
        child: Center(child: SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))),
      );
    }
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: const Color(0xFFF1F2F6),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        children: [
          StreamBuilder<PlayerState>(
            stream: _player.playerStateStream,
            builder: (_, snap) {
              final playing = snap.data?.playing ?? false;
              return IconButton(
                icon: Icon(playing ? Icons.pause_circle_filled : Icons.play_circle_filled, size: 32),
                onPressed: () => playing ? _player.pause() : _player.play(),
              );
            },
          ),
          Expanded(
            child: StreamBuilder<Duration>(
              stream: _player.positionStream,
              builder: (_, snap) {
                final pos = snap.data ?? Duration.zero;
                final total = _player.duration ?? Duration.zero;
                final max = total.inMilliseconds;
                return Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Slider(
                      value: max == 0 ? 0 : (pos.inMilliseconds.clamp(0, max)).toDouble(),
                      max: max == 0 ? 1 : max.toDouble(),
                      onChanged: max == 0 ? null : (v) => _player.seek(Duration(milliseconds: v.toInt())),
                    ),
                    Text('${_fmt(pos)} / ${_fmt(total)}', style: const TextStyle(fontSize: 11, color: Color(0xFF6B7280))),
                  ],
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  static String _fmt(Duration d) {
    final m = d.inMinutes.toString().padLeft(2, '0');
    final s = (d.inSeconds % 60).toString().padLeft(2, '0');
    return '$m:$s';
  }
}

/// 内嵌视频播放器（对齐 PC <video controls>）。controller 随 widget dispose。
class VideoEmbed extends StatefulWidget {
  const VideoEmbed({super.key, required this.url});
  final String url;

  @override
  State<VideoEmbed> createState() => _VideoEmbedState();
}

class _VideoEmbedState extends State<VideoEmbed> {
  late final VideoPlayerController _controller;
  bool _ready = false;
  bool _error = false;

  @override
  void initState() {
    super.initState();
    _controller = VideoPlayerController.networkUrl(Uri.parse(widget.url));
    _controller.initialize().then((_) {
      if (mounted) setState(() => _ready = true);
    }).catchError((_) {
      if (mounted) setState(() => _error = true);
    });
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_error) return _mediaError('视频加载失败');
    if (!_ready) {
      return const SizedBox(
        height: 120,
        child: Center(child: SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))),
      );
    }
    final ratio = _controller.value.aspectRatio;
    return Column(
      children: [
        GestureDetector(
          onTap: () => Navigator.of(context).push(MaterialPageRoute(
            fullscreenDialog: true,
            builder: (_) => VideoPlayerPage(url: widget.url),
          )),
          child: Stack(
            alignment: Alignment.center,
            children: [
              AspectRatio(
                aspectRatio: ratio == 0 ? 16 / 9 : ratio,
                child: VideoPlayer(_controller),
              ),
              const IgnorePointer(
                child: Icon(Icons.fullscreen, color: Colors.white70, size: 32),
              ),
            ],
          ),
        ),
        VideoProgressIndicator(_controller, allowScrubbing: true),
        TextButton.icon(
          onPressed: () => _controller.value.isPlaying ? _controller.pause() : _controller.play(),
          icon: Icon(_controller.value.isPlaying ? Icons.pause : Icons.play_arrow),
          label: Text(_controller.value.isPlaying ? '暂停' : '播放'),
        ),
      ],
    );
  }
}

Widget _mediaError(String msg) => Container(
      padding: const EdgeInsets.all(8),
      decoration: BoxDecoration(
        color: const Color(0xFFFEE2E2),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Text(msg, style: const TextStyle(fontSize: 12, color: Color(0xFF991B1B))),
    );
