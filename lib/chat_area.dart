import 'dart:typed_data';

import 'package:flutter/material.dart';

import 'chat_item.dart';
import 'chat_bubble.dart';

/// 聊天消息流：自管理滚动控制器 + 贴底自动滚 + 置底悬浮钮。
/// 从 device_bubbles.dart 拆出（超 800 行），渲染与滚动行为不变。
class ChatArea extends StatefulWidget {
  const ChatArea({
    super.key,
    required this.items,
    required this.emptyHint,
    required this.seed,
    required this.onTapVideo,
    required this.onTapImage,
    required this.onTapAudio,
    required this.mediaUrl,
    required this.askAI,
    this.avatarBuilder,
  });

  final List<ChatItem> items;
  final String emptyHint;
  final Color seed;
  final ValueChanged<String> onTapVideo;
  final ValueChanged<Uint8List> onTapImage;
  final ValueChanged<ChatItem> onTapAudio;
  final String Function(String path) mediaUrl;
  final ValueChanged<String> askAI;
  final Widget Function(ChatItem)? avatarBuilder;

  @override
  State<ChatArea> createState() => _ChatAreaState();
}

class _ChatAreaState extends State<ChatArea> {
  final ScrollController _scroll = ScrollController();
  String _lastSig = '';
  bool _stickToBottom = true;
  bool _didInitScroll = false;

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final items = widget.items;
    if (items.isEmpty) {
      // 列表被清空（切员工 clearChat）：重置首次置底标志，下次有内容走 jumpTo 直接到底。
      _didInitScroll = false;
      _lastSig = '';
      return Center(
        child: Text(widget.emptyHint, style: TextStyle(fontSize: 17, color: Colors.grey.shade400, letterSpacing: 1)),
      );
    }
    final last = items.isNotEmpty ? items.last : null;
    final sig = '${items.length}|${last?.text.length ?? 0}';
    if (sig != _lastSig) {
      _lastSig = sig;
      if (_stickToBottom) {
        if (!_didInitScroll) {
          // 首次加载历史：jumpTo 直接到底（无动画，比 animateTo 可靠）；图片/异步布局使
          // maxScrollExtent 不准时再补一次 postFrame jumpTo。
          _didInitScroll = true;
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (_scroll.hasClients) _scroll.jumpTo(_scroll.position.maxScrollExtent);
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (_scroll.hasClients) _scroll.jumpTo(_scroll.position.maxScrollExtent);
            });
          });
        } else {
          // 增量更新（尤其含图片/媒体气泡）：图片异步布局使 maxScrollExtent 偏小，
          // 单次 animateTo 会停在图片上方。双 postFrame：第一次 animateTo，第二次再 jumpTo
          // 覆盖图片布局后 maxScrollExtent 变大。二次回调再判 _stickToBottom，防用户期间上滑被强拉回底。
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (_stickToBottom && _scroll.hasClients) {
              _scroll.animateTo(_scroll.position.maxScrollExtent,
                  duration: const Duration(milliseconds: 280), curve: Curves.easeOut);
            }
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (_stickToBottom && _scroll.hasClients) _scroll.jumpTo(_scroll.position.maxScrollExtent);
            });
          });
        }
      }
    }
    return Stack(
      children: [
        NotificationListener<ScrollNotification>(
          onNotification: (n) {
            if (n is ScrollUpdateNotification && n.dragDetails != null && _scroll.hasClients) {
              final atBottom = _scroll.position.pixels >= _scroll.position.maxScrollExtent - 40;
              if (atBottom != _stickToBottom) setState(() => _stickToBottom = atBottom);
            }
            return false;
          },
          child: ListView.separated(
            controller: _scroll,
            padding: const EdgeInsets.symmetric(vertical: 8),
            itemCount: items.length,
            separatorBuilder: (_, __) => const SizedBox(height: 10),
            itemBuilder: (_, i) => ChatBubble(
              item: items[i],
              seed: widget.seed,
              onTapVideo: widget.onTapVideo,
              onTapImage: widget.onTapImage,
              onTapAudio: () => widget.onTapAudio(items[i]),
              mediaUrl: widget.mediaUrl,
              askAI: widget.askAI,
              avatarBuilder: widget.avatarBuilder,
            ),
          ),
        ),
        if (!_stickToBottom)
          Positioned(
            right: 4,
            bottom: 4,
            child: GestureDetector(
              onTap: () {
                setState(() => _stickToBottom = true);
                if (_scroll.hasClients) {
                  _scroll.animateTo(_scroll.position.maxScrollExtent,
                      duration: const Duration(milliseconds: 280), curve: Curves.easeOut);
                }
              },
              child: Container(
                width: 40, height: 40,
                decoration: BoxDecoration(
                  color: Colors.white,
                  shape: BoxShape.circle,
                  boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.15), blurRadius: 8, offset: const Offset(0, 2))],
                ),
                child: const Icon(Icons.keyboard_arrow_down, size: 26, color: Color(0xFF1F2937)),
              ),
            ),
          ),
      ],
    );
  }
}
