part of 'main.dart';

// 右上角「更多」下拉：自绘精致弹层（圆角白卡 + 图标文字行），替代默认 Material 下拉。
// 拆出仅为控制 main.dart 行数，行为不变。
extension MainMenu on DevicePageState {
  // 语音模式大胶囊「按住 说话」状态机（从 main.dart 拆出）：
  //  - 点按（短按 <400ms 抬手）= 切换连续对话开/关（空闲↔连续）。
  //  - 长按 = 单次说话（仅空闲态）：按下>400ms起录、抬手发送；上滑超 80px 进入取消态，抬手不发送。
  // 用纯 Listener 自管手势（不用 GestureDetector）：tap 家族的 onTapCancel 会在手指移动超 tap slop
  // 时就触发，早于上滑阈值，无法区分上滑取消与抬手发送；Listener 不会因手指移动触发任何取消。
  Widget _voicePttButton() {
    final recording = _pttActive;
    final continuous = _sessionActive;
    final thinking = phase == Phase.thinking;
    final speaking = phase == Phase.speaking;
    final listening = phase == Phase.listening;
    final String label;
    final Color bg;
    final Color fg;
    if (recording && _pttCancel) {
      label = '松开 取消';
      bg = const Color(0xFFE5484D);
      fg = Colors.white;
    } else if (recording) {
      label = '聆听中…';
      bg = kSeed;
      fg = Colors.white;
    } else if (listening) {
      label = '聆听中…';
      bg = kSeed;
      fg = Colors.white;
    } else if (thinking) {
      label = '思考中…';
      bg = const Color(0xFF8B5CF6);
      fg = Colors.white;
    } else if (speaking) {
      label = '说话中…';
      bg = const Color(0xFFF97316);
      fg = Colors.white;
    } else if (continuous) {
      label = '连续对话中 点击退出';
      bg = kSeed;
      fg = Colors.white;
    } else {
      label = '点击连续对话 或按住说话';
      bg = ThemePalette.of(context).chipBg;
      fg = ThemePalette.of(context).text;
    }
    void up() {
      _pressTimer?.cancel();
      if (_pressIsLong) {
        if (_pttActive) {
          final cancel = _pttCancel;
          _pttCancel = false;
          setState(() => _pttActive = false);
          if (cancel) {
            _client?.cancelManualTalk();
          } else {
            _client?.endManualTalk();
          }
        }
      } else {
        _toggleTalk();
      }
    }
    return Listener(
      onPointerDown: (e) {
        if (_compacting) { _snack('正在压缩会话上下文…'); return; }
        _pttDownY = e.position.dy;
        _pressIsLong = false;
        _pttCancel = false;
        _pressTimer?.cancel();
        _pressTimer = Timer(const Duration(milliseconds: 400), () {
          _pressIsLong = true;
          if (!_sessionActive) {
            setState(() => _pttActive = true);
            _client?.beginManualTalk();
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
        decoration: BoxDecoration(
          color: bg,
          borderRadius: BorderRadius.circular(24),
        ),
        child: Text(
          label,
          style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: fg),
        ),
      ),
    );
  }

  Future<void> _showMoreMenu(BuildContext context) async {
    final box = _moreBtnKey.currentContext?.findRenderObject() as RenderBox?;
    if (box == null) return;
    final pos = box.localToGlobal(Offset.zero);
    final size = box.size;
    final items = <PopupMenuEntry<String>>[];
    if (_state == ConnState.online) items.add(_menuEntry('new_session', Icons.add_comment_outlined, '新建会话'));
    items.add(_menuEntry('stop_session', Icons.stop_circle_outlined, '中断会话'));
    final sel = await showMenu<String>(
      context: context,
      position: RelativeRect.fromLTRB(pos.dx, pos.dy + size.height + 4, MediaQuery.of(context).size.width - (pos.dx + size.width), pos.dy + size.height + 4),
      color: Colors.white,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.all(Radius.circular(14))),
      elevation: 8,
      items: items,
    );
    switch (sel) {
      case 'new_session': _newSession();
      case 'stop_session': _client?.stopSession();
    }
  }

  PopupMenuItem<String> _menuEntry(String value, IconData icon, String label) {
    return PopupMenuItem<String>(
      value: value,
      height: 52,
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: Row(
        children: [
          Icon(icon, size: 20, color: const Color(0xFF4B5563)),
          const SizedBox(width: 12),
          Text(label, style: const TextStyle(fontSize: 14, color: Color(0xFF1F2937))),
        ],
      ),
    );
  }
}
