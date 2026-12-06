import 'package:flutter/material.dart';
import 'package:video_player/video_player.dart';

/// 全屏视频播放页：黑底，video_player 控件播放（ExoPlayer，支持 Range 边下边播），返回键关闭。
class VideoPlayerPage extends StatefulWidget {
  final String url;
  const VideoPlayerPage({super.key, required this.url});

  @override
  State<VideoPlayerPage> createState() => _VideoPlayerPageState();
}

class _VideoPlayerPageState extends State<VideoPlayerPage> {
  late VideoPlayerController _controller;
  bool _ready = false;
  String? _error;
  Duration? _dragPos;

  @override
  void initState() {
    super.initState();
    _controller = VideoPlayerController.networkUrl(Uri.parse(widget.url))
      ..initialize().then((_) {
        if (!mounted) return;
        setState(() => _ready = true);
        _controller.play();
      }).catchError((e) {
        if (!mounted) return;
        setState(() => _error = '播放失败：$e');
      });
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      body: SafeArea(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Expanded(
              child: Center(
                child: _error != null
                    ? Text(_error!, style: const TextStyle(color: Colors.white))
                    : _ready
                        ? AspectRatio(
                            aspectRatio: _controller.value.aspectRatio,
                            child: VideoPlayer(_controller),
                          )
                        : const CircularProgressIndicator(color: Colors.white),
              ),
            ),
            if (_ready) _buildSeekBar(),
          ],
        ),
      ),
      floatingActionButton: _ready
          ? FloatingActionButton(
              backgroundColor: Colors.white24,
              onPressed: () =>
                  setState(() => _controller.value.isPlaying ? _controller.pause() : _controller.play()),
              child: Icon(_controller.value.isPlaying ? Icons.pause : Icons.play_arrow, color: Colors.white),
            )
          : null,
    );
  }

  // 可拖动进度条：拖动时本地追影位置，松手 seek。position 用 ValueListenableBuilder 实时刷新。
  Widget _buildSeekBar() {
    final total = _controller.value.duration;
    return ValueListenableBuilder<VideoPlayerValue>(
      valueListenable: _controller,
      builder: (_, val, __) {
        final pos = _dragPos ?? val.position;
        final max = total.inMilliseconds;
        return Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: Row(
            children: [
              Text(_fmt(pos), style: const TextStyle(color: Colors.white, fontSize: 12)),
              Expanded(
                child: Slider(
                  value: max == 0 ? 0 : (pos.inMilliseconds.clamp(0, max)).toDouble(),
                  max: max == 0 ? 1 : max.toDouble(),
                  onChanged: (v) => setState(() => _dragPos = Duration(milliseconds: v.toInt())),
                  onChangeEnd: (v) {
                    _controller.seekTo(Duration(milliseconds: v.toInt()));
                    _dragPos = null;
                  },
                ),
              ),
              Text(_fmt(total), style: const TextStyle(color: Colors.white, fontSize: 12)),
            ],
          ),
        );
      },
    );
  }

  static String _fmt(Duration d) {
    final m = d.inMinutes.toString().padLeft(2, '0');
    final s = (d.inSeconds % 60).toString().padLeft(2, '0');
    return '$m:$s';
  }
}
