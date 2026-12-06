import 'dart:async';
import 'package:flutter/material.dart';

import 'theme_colors.dart';

// 语音大胶囊「按住 说话」共享组件（单聊/群聊共用一套）：
//  - 点按（短按 <400ms 抬手）= onTap。
//  - 长按 = 单次说话：按下>400ms 起录（canStartLong 允许时）、抬手发送；上滑超 80px 进取消态，抬手不发送。
// 差异（状态文案、短按/录音行为、按下拦截）全部由调用方回调注入。
class VoicePttButton extends StatefulWidget {
  const VoicePttButton({
    super.key,
    required this.seed,
    required this.continuous,
    this.thinking = false,
    this.speaking = false,
    this.listening = false,
    required this.canStartLong,
    required this.onTap,
    required this.onLongStart,
    required this.onLongEnd,
    this.block,
    this.onBlocked,
  });

  final Color seed;
  final bool continuous;
  final bool thinking;
  final bool speaking;
  final bool listening;
  // 长按触发时是否允许起录（单聊=!连续会话中；群聊=!连续会话中）。
  final bool Function() canStartLong;
  final VoidCallback onTap;
  final VoidCallback onLongStart;
  final void Function(bool cancel) onLongEnd;
  // 按下时拦截：返回非空提示语则忽略本次按下（单聊压缩会话中）。
  final String? Function()? block;
  final void Function(String msg)? onBlocked;

  @override
  State<VoicePttButton> createState() => _VoicePttButtonState();
}

class _VoicePttButtonState extends State<VoicePttButton> {
  Timer? _pressTimer;
  bool _pressIsLong = false;
  bool _pttActive = false;
  bool _pttCancel = false;
  bool _blocked = false;
  double _pttDownY = 0;

  @override
  void dispose() {
    _pressTimer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final pal = ThemePalette.of(context);
    final String label;
    final Color bg;
    final Color fg;
    if (_pttActive && _pttCancel) {
      label = '松开取消'; bg = const Color(0xFFE5484D); fg = Colors.white;
    } else if (_pttActive) {
      label = '聆听中…'; bg = widget.seed; fg = Colors.white;
    } else if (widget.listening) {
      label = '聆听中…'; bg = widget.seed; fg = Colors.white;
    } else if (widget.thinking) {
      label = '思考中…'; bg = const Color(0xFF8B5CF6); fg = Colors.white;
    } else if (widget.speaking) {
      label = '说话中…'; bg = const Color(0xFFF97316); fg = Colors.white;
    } else if (widget.continuous) {
      label = '连续对话中点击退出'; bg = widget.seed; fg = Colors.white;
    } else {
      label = '点击连续对话或按住说话'; bg = pal.chipBg; fg = pal.text;
    }
    void up() {
      _pressTimer?.cancel();
      if (_blocked) { _blocked = false; return; }
      if (_pressIsLong) {
        if (_pttActive) {
          final cancel = _pttCancel;
          _pttCancel = false;
          setState(() => _pttActive = false);
          widget.onLongEnd(cancel);
        }
      } else {
        widget.onTap();
      }
    }
    return Listener(
      onPointerDown: (e) {
        final b = widget.block?.call();
        if (b != null) { _blocked = true; widget.onBlocked?.call(b); return; }
        _pttDownY = e.position.dy;
        _pressIsLong = false;
        _pttCancel = false;
        _pressTimer?.cancel();
        _pressTimer = Timer(const Duration(milliseconds: 400), () {
          _pressIsLong = true;
          if (widget.canStartLong()) {
            setState(() => _pttActive = true);
            widget.onLongStart();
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
}
