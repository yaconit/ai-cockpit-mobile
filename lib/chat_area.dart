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
    this.speaking = false,
    this.onRefresh,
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
  // 语音播报进行中：为 true 时不拉底（只居中当前高亮气泡），避免新气泡产生把页面拉底又跳回致抖动。
  final bool speaking;
  // 上拉刷新（到底后继续上滑触发）：重拉当前会话历史。null=不提供刷新（如群聊页暂不接）。
  final Future<void> Function()? onRefresh;

  @override
  State<ChatArea> createState() => _ChatAreaState();
}

class _ChatAreaState extends State<ChatArea> {
  final ScrollController _scroll = ScrollController();
  String _lastSig = '';
  bool _stickToBottom = true;
  bool _didInitScroll = false;
  // 播报高亮气泡居中：给当前高亮气泡挂 key，高亮变化时 ensureVisible 居中。
  final GlobalKey _hlKey = GlobalKey();
  int _lastHlIndex = -1;
  // 上拉刷新状态：到底后继续上滑触发 onRefresh 重拉历史，_refreshing 期间显指示器防重入。
  bool _refreshing = false;
  double _pullPx = 0;

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  // 上拉刷新：到底后继续上滑触发，重拉当前会话历史，期间显指示器防重入。
  Future<void> _triggerRefresh() async {
    if (_refreshing || widget.onRefresh == null) return;
    setState(() => _refreshing = true);
    try {
      await widget.onRefresh!();
    } finally {
      _pullPx = 0;
      if (mounted) setState(() => _refreshing = false);
    }
  }

  // 微信式时间分隔：与上一条间隔 >5 分钟才在该条上方插居中时间；第一条不显示。
  bool _needTimeSep(List<ChatItem> items, int i) {
    if (i == 0) return false;
    final cur = items[i].tsMs;
    if (cur <= 0) return false;
    final prev = items[i - 1].tsMs;
    if (prev <= 0) return true;
    return cur - prev > 5 * 60 * 1000;
  }

  // 微信分级时间：今天 时:分 / 昨天 时:分 / 本周内 星期X 时:分 / 今年内 M月D日 时:分 / 跨年 YYYY年M月D日 时:分。
  String _wxTime(int ms) {
    final dt = DateTime.fromMillisecondsSinceEpoch(ms);
    final now = DateTime.now();
    final hm = '${dt.hour.toString().padLeft(2, '0')}:${dt.minute.toString().padLeft(2, '0')}';
    final today = DateTime(now.year, now.month, now.day);
    final that = DateTime(dt.year, dt.month, dt.day);
    final dayDiff = today.difference(that).inDays;
    if (dayDiff == 0) return hm;
    if (dayDiff == 1) return '昨天 $hm';
    if (dayDiff >= 2 && dayDiff <= 6) {
      const wk = ['星期一', '星期二', '星期三', '星期四', '星期五', '星期六', '星期日'];
      return '${wk[dt.weekday - 1]} $hm';
    }
    if (dt.year == now.year) return '${dt.month}月${dt.day}日 $hm';
    return '${dt.year}年${dt.month}月${dt.day}日 $hm';
  }

  Widget _timeSep(int ms) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Center(
        child: Text(_wxTime(ms), style: TextStyle(fontSize: 11, color: Colors.grey.shade500)),
      ),
    );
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
    final sigChanged = sig != _lastSig;
    _lastSig = sig;
    // 当前播报高亮气泡索引（从尾往前找第一个 highlight!=-1）。
    int hlIndex = -1;
    for (var i = items.length - 1; i >= 0; i--) {
      if (items[i].highlight != -1) { hlIndex = i; break; }
    }
    final hlChanged = hlIndex != _lastHlIndex;
    _lastHlIndex = hlIndex;
    if (!_didInitScroll) {
      // 首次加载历史：jumpTo 直接到底（无动画，比 animateTo 可靠）；图片/异步布局使
      // maxScrollExtent 不准时再补一次 postFrame jumpTo。
      if (sigChanged) {
        _didInitScroll = true;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (_scroll.hasClients) _scroll.jumpTo(_scroll.position.maxScrollExtent);
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (_scroll.hasClients) _scroll.jumpTo(_scroll.position.maxScrollExtent);
          });
        });
      }
    } else if (sigChanged && last?.isUser == true) {
      // 用户主动发消息（最后一条是 user 气泡）：强制置底看自己刚发的，无视之前上滑/stick/speaking。
      _stickToBottom = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_scroll.hasClients) _scroll.jumpTo(_scroll.position.maxScrollExtent);
      });
    } else if (hlIndex >= 0) {
      // 播报中：仅当高亮切到另一个气泡（hlChanged）才居中一次。
      // 字幕 token 增长不重新居中（否则每 token 跑一次居中动画→屏幕持续颤）。
      if (hlChanged) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!_stickToBottom) return;
          final c = _hlKey.currentContext;
          if (c != null) Scrollable.ensureVisible(c, alignment: 0.5, duration: const Duration(milliseconds: 280), curve: Curves.easeOut);
        });
      }
    } else if (sigChanged && !widget.speaking) {
      // 非播报增量（尤其含图片/媒体气泡）：图片异步布局使 maxScrollExtent 偏小，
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
    return Stack(
      children: [
        NotificationListener<ScrollNotification>(
          onNotification: (n) {
            if (!_scroll.hasClients) return false;
            if (n is ScrollUpdateNotification) {
              final atBottom = _scroll.position.pixels >= _scroll.position.maxScrollExtent - 40;
              if (!atBottom) {
                if (_stickToBottom) setState(() => _stickToBottom = false);
                if (n.dragDetails != null) _pullPx = 0;
              } else if (n.dragDetails != null) {
                if (!_stickToBottom) setState(() => _stickToBottom = true);
              }
            }
            // 上拉刷新：贴底后继续上拖——到底后拖拽走 OverscrollNotification（过界）。
            // 累计超阈值只置「待刷新」（显「松开立即刷新」），松手(ScrollEnd)才真刷新，同微信小程序。
            if (widget.onRefresh != null && !_refreshing) {
              if (n is OverscrollNotification && _scroll.hasClients) {
                final atBottom = _scroll.position.pixels >= _scroll.position.maxScrollExtent - 40;
                if (atBottom && n.overscroll > 0) {
                  _pullPx += n.overscroll;
                  debugPrint('[PULLUP] overscroll=${n.overscroll} acc=$_pullPx');
                  if (mounted) setState(() {});
                } else if (!atBottom && _pullPx > 0) {
                  if (mounted) setState(() => _pullPx = 0);
                }
              } else if (n is ScrollEndNotification) {
                // 松手：拖够→刷新；不够→回退。
                if (_pullPx >= 55) { _pullPx = 0; _triggerRefresh(); }
                else if (_pullPx > 0 && mounted) setState(() => _pullPx = 0);
              }
            }
            return false;
          },
          child: ListView.separated(
            controller: _scroll,
            padding: const EdgeInsets.symmetric(vertical: 8),
            itemCount: items.length,
            separatorBuilder: (_, __) => const SizedBox(height: 10),
            itemBuilder: (_, i) {
              final sep = _needTimeSep(items, i);
              final bubble = ChatBubble(
                key: items[i].highlight != -1 ? _hlKey : null,
                item: items[i],
                seed: widget.seed,
                onTapVideo: widget.onTapVideo,
                onTapImage: widget.onTapImage,
                onTapAudio: () => widget.onTapAudio(items[i]),
                mediaUrl: widget.mediaUrl,
                askAI: widget.askAI,
                avatarBuilder: widget.avatarBuilder,
              );
              if (!sep) return bubble;
              return Column(
                children: [_timeSep(items[i].tsMs), bubble],
              );
            },
          ),
        ),
        if (widget.onRefresh != null)
          Positioned(
            bottom: 12,
            left: 0,
            right: 0,
            child: IgnorePointer(
              child: AnimatedOpacity(
                opacity: _refreshing ? 1 : (_pullPx > 4 ? 1 : 0),
                duration: const Duration(milliseconds: 140),
                child: Center(
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
                    decoration: BoxDecoration(
                      color: Theme.of(context).colorScheme.surface,
                      borderRadius: BorderRadius.circular(16),
                      boxShadow: [BoxShadow(color: Colors.black.withOpacity(0.12), blurRadius: 6, offset: const Offset(0, 2))],
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (_refreshing)
                          Padding(
                            padding: const EdgeInsets.only(right: 8),
                            child: SizedBox(width: 15, height: 15, child: CircularProgressIndicator(strokeWidth: 2, color: widget.seed)),
                          ),
                        Text(
                          _refreshing
                              ? '正在刷新…'
                              : (_pullPx >= 55 ? '松开立即刷新' : '上拉刷新'),
                          style: TextStyle(fontSize: 13, color: Theme.of(context).colorScheme.onSurface),
                        ),
                      ],
                    ),
                  ),
                ),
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
