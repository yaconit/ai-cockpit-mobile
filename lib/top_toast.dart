import 'dart:async';

import 'package:flutter/material.dart';

/// 顶部 banner 提示（替代底部 SnackBar）。Overlay 插顶部安全区内，深色白字圆角，
/// 2.5s 后淡出，可点关闭。
void showTopToast(BuildContext context, String message) {
  final overlay = Overlay.of(context, rootOverlay: true);
  late final OverlayEntry entry;
  var removed = false;
  entry = OverlayEntry(
    builder: (_) => _TopToast(
      message: message,
      onDone: () {
        if (removed) return;
        removed = true;
        entry.remove();
      },
    ),
  );
  overlay.insert(entry);
}

class _TopToast extends StatefulWidget {
  final String message;
  final VoidCallback onDone;
  const _TopToast({required this.message, required this.onDone});

  @override
  State<_TopToast> createState() => _TopToastState();
}

class _TopToastState extends State<_TopToast> with SingleTickerProviderStateMixin {
  late final AnimationController _c =
      AnimationController(vsync: this, duration: const Duration(milliseconds: 260));
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _c.forward();
    _timer = Timer(const Duration(milliseconds: 2500), _fadeOut);
  }

  void _fadeOut() {
    _c.reverse().whenComplete(widget.onDone);
  }

  @override
  void dispose() {
    _timer?.cancel();
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final top = MediaQuery.of(context).padding.top;
    final curved = CurvedAnimation(parent: _c, curve: Curves.easeOut);
    return Positioned(
      top: top + 12,
      left: 12,
      right: 12,
      child: Material(
        color: Colors.transparent,
        child: FadeTransition(
          opacity: curved,
          child: SlideTransition(
            position: Tween<Offset>(begin: const Offset(0, -0.4), end: Offset.zero).animate(curved),
            child: GestureDetector(
              onTap: _fadeOut,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                decoration: BoxDecoration(
                  color: const Color(0xE61F2937),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Text(
                  widget.message,
                  style: const TextStyle(color: Colors.white, fontSize: 14),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
