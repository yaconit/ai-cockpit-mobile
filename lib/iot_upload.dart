part of 'iot_device_client.dart';

// 视频/大文件上传（multipart POST /device/upload）。后端按 cur_group 决定落群/单聊，
// 前端只负责上传 + 拿回可预览 url + 本地加视频气泡。
extension IotUpload on IotDeviceClient {
  // 单聊发视频：上传 → 加右侧视频气泡。返回 null=成功，非空=错误文本。
  Future<String?> sendVideo(String filePath) async {
    final (url, err) = await _uploadVideo(filePath);
    if (err != null) return err;
    chatItems.add(ChatItem.video(url, isUser: true));
    if (chatItems.length > 60) chatItems.removeAt(0);
    _notify();
    return null;
  }

  // 群发视频：上传（后端按 cur_group 落群）→ 加群右侧视频气泡。返回 null=成功，非空=错误文本。
  Future<String?> sendGroupVideo(String filePath) async {
    final (url, err) = await _uploadVideo(filePath);
    if (err != null) return err;
    final it = ChatItem.video(url, isUser: true);
    it.senderName = '我';
    groupItems.add(it);
    if (groupItems.length > 200) groupItems.removeAt(0);
    _notify();
    return null;
  }

  // 单聊发任意文件：上传（/device/upload 不限类型）→ 加右侧文件气泡。返回 null=成功，非空=错误文本。
  Future<String?> sendFile(String filePath) async {
    final (url, err) = await _uploadVideo(filePath);
    if (err != null) return err;
    final name = filePath.split(Platform.pathSeparator).last;
    chatItems.add(ChatItem.fileUrl(name, url, isUser: true));
    if (chatItems.length > 60) chatItems.removeAt(0);
    _notify();
    return null;
  }

  // 群发任意文件：上传（后端按 cur_group 落群）→ 加群右侧文件气泡。返回 null=成功，非空=错误文本。
  Future<String?> sendGroupFile(String filePath) async {
    final (url, err) = await _uploadVideo(filePath);
    if (err != null) return err;
    final name = filePath.split(Platform.pathSeparator).last;
    final it = ChatItem.fileUrl(name, url, isUser: true);
    it.senderName = '我';
    groupItems.add(it);
    if (groupItems.length > 200) groupItems.removeAt(0);
    _notify();
    return null;
  }

  // multipart 上传到 /device/upload，返回 (url, error)。url 为后端已带鉴权参数的完整 /device/media URL。
  Future<(String url, String? error)> _uploadVideo(String filePath) async {
    if (!await _ensureOnline()) return ('', '连接未就绪，发送失败');
    final f = File(filePath);
    if (!await f.exists()) return ('', '文件不存在');
    final bytes = await f.readAsBytes();
    if (bytes.isEmpty) return ('', '文件为空');
    final name = filePath.split(Platform.pathSeparator).last;
    final url = 'http://$host:$port/device/upload?id=${Uri.encodeQueryComponent(deviceId)}&token=${Uri.encodeQueryComponent(token)}';
    const boundary = '----CockpitUploadBoundary7MA4YWxkTrZu0gW';
    final head = '--$boundary\r\n'
        'Content-Disposition: form-data; name="file"; filename="${Uri.encodeQueryComponent(name)}"\r\n'
        'Content-Type: application/octet-stream\r\n\r\n';
    final tail = '\r\n--$boundary--\r\n';
    try {
      final req = await HttpClient().postUrl(Uri.parse(url));
      req.persistentConnection = false;
      req.headers.set(HttpHeaders.contentTypeHeader, 'multipart/form-data; boundary=$boundary');
      req.contentLength = utf8.encode(head).length + bytes.length + utf8.encode(tail).length;
      req.add(head.codeUnits);
      req.add(bytes);
      req.add(tail.codeUnits);
      final resp = await req.close().timeout(const Duration(seconds: 60));
      final text = await resp.transform(utf8.decoder).join().timeout(const Duration(seconds: 10));
      if (resp.statusCode >= 400) {
        String msg = 'HTTP ${resp.statusCode}';
        try {
          final j = jsonDecode(text);
          if (j is Map) msg = (j['error'] ?? j['msg'] ?? msg).toString();
        } catch (_) {}
        return ('', '上传失败：$msg');
      }
      final j = jsonDecode(text);
      if (j is Map && j['ok'] == true) {
        final u = (j['url'] ?? '').toString();
        if (u.isNotEmpty) return (u, null);
        return ('', '上传返回无 url');
      }
      return ('', '上传失败：${(j is Map ? (j['error'] ?? j['msg'] ?? '') : '').toString()}');
    } catch (e) {
      return ('', '上传失败：$e');
    }
  }
}
