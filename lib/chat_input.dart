import 'package:flutter/material.dart';

import 'theme_colors.dart';

// 微信式模式切换输入栏：左模式切换钮 + 中间(文字模式=输入框 / 语音模式=按住说话大胶囊) + 右拍照(+)。
// 语音大胶囊(voicePttButton)由 main 传入，复用现有长按录音状态机，本组件只管模式切换与外观。
class ChatInputBar extends StatefulWidget {
  const ChatInputBar({
    super.key,
    required this.voicePttButton,
    required this.controller,
    required this.onSend,
    required this.onPhoto,
    this.compacting = false,
    this.onBlocked,
  });

  final Widget voicePttButton;
  final TextEditingController controller;
  final VoidCallback onSend;
  final VoidCallback onPhoto;
  final bool compacting;
  final VoidCallback? onBlocked;

  @override
  State<ChatInputBar> createState() => ChatInputBarState();
}

class ChatInputBarState extends State<ChatInputBar> {
  bool _voiceMode = true; // 默认语音模式（按住说话）

  void setVoiceMode(bool v) {
    if (_voiceMode == v) return;
    setState(() => _voiceMode = v);
  }

  @override
  Widget build(BuildContext context) {
    final pal = ThemePalette.of(context);
    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        // 左模式切换钮：文字模式显声波(点→语音)，语音模式显键盘(点→文字)。
        GestureDetector(
          onTap: () {
            if (widget.compacting) { widget.onBlocked?.call(); return; }
            setState(() => _voiceMode = !_voiceMode);
          },
          child: Container(
            width: 44,
            height: 44,
            decoration: BoxDecoration(shape: BoxShape.circle, color: pal.chipBg),
            child: Icon(_voiceMode ? Icons.keyboard_alt_outlined : Icons.mic, size: 24, color: pal.subText),
          ),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: _voiceMode
              ? widget.voicePttButton
              : Container(
                  constraints: const BoxConstraints(minHeight: 44),
                  padding: const EdgeInsets.only(left: 14, right: 4),
                  decoration: BoxDecoration(
                    color: pal.chipBg,
                    borderRadius: BorderRadius.circular(24),
                  ),
                  child: TextField(
                    controller: widget.controller,
                    enabled: !widget.compacting,
                    minLines: 1,
                    maxLines: 4,
                    textAlign: TextAlign.center,
                    textInputAction: TextInputAction.send,
                    onSubmitted: (_) => widget.onSend(),
                    textCapitalization: TextCapitalization.sentences,
                    style: TextStyle(fontSize: 15, color: pal.text),
                    decoration: InputDecoration(
                      isCollapsed: true,
                      contentPadding: const EdgeInsets.symmetric(vertical: 12),
                      border: InputBorder.none,
                      hintText: widget.compacting ? '正在压缩会话上下文…' : '发消息…',
                      hintStyle: TextStyle(fontSize: 15, color: pal.hintText),
                    ),
                  ),
                ),
        ),
        const SizedBox(width: 8),
        GestureDetector(
          onTap: () {
            if (widget.compacting) { widget.onBlocked?.call(); return; }
            widget.onPhoto();
          },
          child: Container(
            width: 44,
            height: 44,
            decoration: BoxDecoration(shape: BoxShape.circle, color: pal.chipBg),
            child: Icon(Icons.add, size: 24, color: pal.subText),
          ),
        ),
      ],
    );
  }
}
