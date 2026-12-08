part of 'main.dart';

enum _MediaPick { camera, gallery, file }

bool _isVideoPath(String p) {
  final s = p.toLowerCase();
  return s.endsWith('.mp4') || s.endsWith('.mov') || s.endsWith('.webm') || s.endsWith('.mkv') || s.endsWith('.avi');
}

// 聊天发图（拍照/相册选图 + image_picker lost-data 兜底）（从 main.dart 拆出，main 超 800 行）。
// 行为与对外接口不变。
extension MainPhoto on DevicePageState {
  // 附件菜单横向项：图标在上、文字在下，点击 pop 对应选项。
  Widget _mediaAction(BuildContext ctx, IconData icon, String label, _MediaPick pick) {
    return InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: () => Navigator.of(ctx).pop(pick),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 10),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 30, color: kSeed),
            const SizedBox(height: 8),
            Text(label, style: const TextStyle(fontSize: 13)),
          ],
        ),
      ),
    );
  }

  Future<void> _takePhoto() async {
    final c = _client;
    if (c == null || _state != ConnState.online) {
      if (mounted) _snack('请先连接网关');
      return;
    }
    final src = await showModalBottomSheet<_MediaPick>(
      context: context,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 18, 12, 18),
          child: Row(
            children: [
              Expanded(child: _mediaAction(ctx, Icons.photo_camera, '拍照', _MediaPick.camera)),
              Expanded(child: _mediaAction(ctx, Icons.photo_library, '从相册选择', _MediaPick.gallery)),
              Expanded(child: _mediaAction(ctx, Icons.insert_drive_file_outlined, '文件', _MediaPick.file)),
            ],
          ),
        ),
      ),
    );
    if (src == null) return;
    if (src == _MediaPick.file) {
      await _pickAndSendFile();
      return;
    }
    final picker = ImagePicker();
    List<XFile> picked = const [];
    try {
      if (src == _MediaPick.gallery) {
        // 相册：一次同时选图片+视频，按后缀分流发送。
        picked = await picker.pickMultipleMedia();
      } else {
        final x = await picker.pickImage(source: ImageSource.camera, imageQuality: 80, maxWidth: 1280);
        picked = x == null ? const [] : [x];
      }
    } catch (_) {
      // MIUI 选图/拍照时会重建 Activity，image_picker 回传通道已关闭抛
      // "Cannot add event after closing"，但结果已存 native cache，retrieveLostData 取回。
      picked = await _recoverLostImages(picker);
    }
    if (picked.isEmpty) {
      if (mounted) _snack('未选择媒体（选择未成功）');
      return;
    }
    String? fail;
    int sent = 0;
    for (final x in picked) {
      // 选图/拍照回前台会触发 resumed→_connect 替换 _client（旧实例已 dispose）。
      // 发送时必须读最新 _client，不能用开头捕获的旧 c（往已 dispose 实例发会抛）。
      final cli = _client ?? c;
      if (_isVideoPath(x.path)) {
        final r = await cli.sendVideo(x.path);
        if (r != null) fail = r; else sent++;
      } else {
        // 单张图片：进编辑页（裁剪/标注），取消则跳过该图；多张连选不逐个编辑（避免反复弹窗）。
        Uint8List? bytes = await x.readAsBytes();
        if (picked.length == 1) {
          bytes = await ImageEditorPage.open(context, bytes);
          if (bytes == null) continue;
        }
        final r = await cli.sendImage(bytes);
        if (r != null) fail = r; else sent++;
      }
    }
    // 发图触发的重连可能走 client 内部路径连上，changes 流时序不可靠，主动读 _client.state 兜底同步 _state。
    if (mounted) setState(() => _state = _client?.state ?? _state);
    if (mounted) _snack(fail ?? '已发送 $sent 个媒体');
  }

  // 选任意文件 → multipart 上传 /device/upload（不限类型）→ 本地加右侧文件气泡。
  Future<void> _pickAndSendFile() async {
    final cli = _client;
    if (cli == null || _state != ConnState.online) {
      if (mounted) _snack('请先连接网关');
      return;
    }
    FilePickerResult? r;
    try {
      r = await FilePicker.platform.pickFiles(allowMultiple: false, type: FileType.any);
    } catch (e) {
      if (mounted) _snack('选文件失败: $e');
      return;
    }
    final path = r?.files.single.path;
    if (path == null) return;
    if (mounted) _snack('文件上传中…');
    final err = await cli.sendFile(path);
    if (mounted) setState(() => _state = _client?.state ?? _state);
    if (mounted) _snack(err ?? '已发送文件');
  }

  // 选视频 → multipart 上传 /device/upload → 本地加右侧视频气泡（后端落会话/群）。
  Future<void> _pickAndSendVideo() async {
    final picker = ImagePicker();
    XFile? v;
    try {
      v = await picker.pickVideo(source: ImageSource.gallery);
    } catch (_) {
      final r = await picker.retrieveLostData();
      if (r.file != null && _isVideoPath(r.file!.path)) v = r.file;
    }
    if (v == null) return;
    final cli = _client;
    if (cli == null) { if (mounted) _snack('连接未就绪'); return; }
    if (mounted) _snack('视频上传中…');
    final err = await cli.sendVideo(v.path);
    if (mounted) setState(() => _state = _client?.state ?? _state);
    if (mounted) _snack(err ?? '已发送视频');
  }

  // 从 image_picker 的 lost-data cache 取回被 Activity 重建丢掉的图片。
  Future<List<XFile>> _recoverLostImages(ImagePicker picker) async {
    try {
      final r = await picker.retrieveLostData();
      if (r.isEmpty) return const [];
      if (r.files != null && r.files!.isNotEmpty) return r.files!;
      if (r.file != null) return [r.file!];
      return const [];
    } catch (_) {
      return const [];
    }
  }
}
