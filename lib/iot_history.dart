part of 'iot_device_client.dart';

// IotDeviceClient 的历史回放（loadHistory：解析复用 history_parse.dart 的 parseHistoryRows）。
final RegExp _mediaRe = RegExp(r'MEDIA:(.*)');

extension IotHistory on IotDeviceClient {
  // 回填实时气泡 seq（row_id 帧驱动）。assistant→第一个未标记 assistant 文本气泡；
  // user→最近一个未标记 user 文本气泡（乐观气泡）。实时气泡与落库行 1:1，按到达顺序对齐。
  void _markSeq(String role, int seq) {
    if (role == 'assistant') {
      for (final it in chatItems) {
        if (it.isText && !it.isUser && it.seq == -1) { it.seq = seq; return; }
      }
      // 本轮气泡还没建（row_id 先于首条 subtitle 到达）：先建一个空 assistant 气泡标 seq，
      // 后续 subtitle 会 append 进它（_newBubblePending 置 false 防再开新泡）。保证任意时序都能按 seq 去重。
      if (_newBubblePending) {
        final it = ChatItem.text('', isUser: false);
        it.seq = seq;
        chatItems.add(it);
        _newBubblePending = false;
        if (chatItems.length > 60) chatItems.removeAt(0);
      }
    } else if (role == 'user') {
      for (var i = chatItems.length - 1; i >= 0; i--) {
        final it = chatItems[i];
        if (it.isText && it.isUser && it.seq == -1) { it.seq = seq; return; }
      }
    }
  }

  /// 把后端历史消息灌进气泡（按 role：user→右气泡，其余→左气泡；tool/system 跳过）。
  /// 图片消息正文 content 存 [[IMG:n]] 占位符，图片本体在 images 字段（{mimeType,url,data}，data=base64）。
  void loadHistory(List<Map<String, dynamic>> rows, {bool force = false, bool replace = false}) {
    // 实时流正在生成本轮（running）且本地已有内容时才不合并历史：避免服务端落库全文与实时流 partial
    // 对同一条消息各留一份。冷启动/本地 chatItems 为空时不存在重复风险，必须加载历史（否则界面空）。
    // force=true：重连补历史专用——本地 chatItems 是上次连接留下的（非本轮实时 partial），
    // 合并去重已按 seq 去重不会重复，必须跳过本守卫补回后台期间网关侧新产生的消息。
    if (!force && !replace && agentRunStatus == 'running' && chatItems.isNotEmpty) return;
    // 合并而非 clear 重拉：服务端全量 + 本地未落库尾部（切后台期间刚发的）。
    // 去重口径：服务端 row 有 seq 但本地发送无 seq、user_text 回推不带 seq，两端无共同稳定 id，
    // 只能按内容签名去重（文本精确，图片/媒体按字节长度/url 近似）。
    final server = parseHistoryRows(rows, _mediaUrl);
    // server 内部去重：一轮多工具轮会落库多条内容相同的相邻 assistant 消息（如多次截屏同一描述），
    // 不去重会渲染成重复气泡。只去相邻的相同 assistant 文本（isUser=false），保留 user 行（用户可能故意连发相同）。
    final deduped = <ChatItem>[];
    for (final it in server) {
      if (it.isText && !it.isUser && deduped.isNotEmpty) {
        final prev = deduped.last;
        // 归一化相等（去空白/标点/下划线）：core 可能落库同内容但 markdown 符号不同的相邻 assistant
        // 消息（如一条带 asr_engine_pc 下划线、一条去符号），精确相等拦不住。
        if (prev.isText && !prev.isUser && _normText(prev.text) == _normText(it.text)) continue;
      }
      deduped.add(it);
    }
    // 本地有但服务端无匹配的（刚发未落库）保留，追加到服务端全量尾部。
    // 去重优先按 seq（row_id 帧已回填的实时气泡）：server 有同 seq → 丢本地用 server 版。
    // seq==-1（还没收到 row_id 的极新气泡）退回内容签名兜底。
    final serverSeqs = deduped.map((it) => it.seq).where((s) => s >= 0).toSet();
    final serverText = deduped
        .where((it) => it.isText)
        .map((it) => _normText(it.text))
        .where((s) => s.isNotEmpty)
        .toList();
    final serverSig = deduped.map(_itemSig).toSet();
    bool isDup(ChatItem it) {
      if (it.seq >= 0) return serverSeqs.contains(it.seq);
      if (it.isText) {
        // seq<0 实时 partial 气泡：与 server 落库版同源（流式），整段 norm 必互相包含（任一方向）。
        // 先整段包含判重（短者>=8 防短文本误伤）：partial 末尾追加 token 会让按行切段的 every 漏判
        // （追加段 server 里没有），整段包含能兜住。
        final full = _normText(it.text);
        if (full.length >= 8 && serverText.any((s) => s.length >= 8 && (s == full || s.contains(full) || full.contains(s)))) {
          return true;
        }
        // 图片投会话时 core 喂模型的正文是 [[IMG:n]] 占位符（图片本体另走 image 帧）。
        // 实时转推回设备时若原样渲染会多出一个「[[IMG:0]]」文字气泡，与历史路径（history_parse 剥占位符）对齐：
        // 先剥掉 [[IMG:n]]，剥完为空（纯图片消息）就不渲染文字气泡。
        // 实时气泡 text 可能含字面 MEDIA 行（_bubbleText 渲染成卡片），server 侧已按 _emitText
        // 把 MEDIA 行拆成独立媒体卡片、文本气泡不含 path。去重须同口径：按 MEDIA 行切段逐段比对，
        // 全部段都在 server 才判重（防含图/文件轮次的实时气泡与 server 版重复并存）。
        final segs = _textSegs(it.text);
        if (segs.isEmpty) return false;
        return segs.every((n) => n.length < 8
            ? serverText.contains(n)
            : serverText.any((s) => s == n || s.contains(n) || (n.length >= 16 && n.contains(s))));
      }
      final s = _itemSig(it);
      return s.isNotEmpty && serverSig.contains(s);
    }
    final localOnly = replace ? <ChatItem>[] : chatItems.where((it) => !isDup(it)).toList();
    debugPrint('[HIST] server=${deduped.length} local=${chatItems.length} localOnly=${localOnly.length}');
    for (final it in localOnly) {
      final n = _normText(it.text);
      debugPrint('[LOCALONLY] seq=${it.seq} user=${it.isUser} len=${n.length} norm=${n.length < 30 ? n : n.substring(0, 30)}');
    }
    chatItems
      ..clear()
      ..addAll(deduped)
      ..addAll(localOnly);
    if (chatItems.length > 60) chatItems.removeRange(0, chatItems.length - 60);
    // 图片走 Image.network(/device/media?path=)，按 url 缓存。同 path 内容被覆盖时 url 不变，
    // 旧缓存图会盖住新内容（列表显示旧图）。每次重载历史清掉图片内存缓存，强制按当前内容重取。
    PaintingBinding.instance.imageCache.clear();
    // 诊断：打印最终列表尾部 8 条（定位底部相邻重复到底是什么）。
    final tail = chatItems.length <= 8 ? chatItems : chatItems.sublist(chatItems.length - 8);
    for (var i = 0; i < tail.length; i++) {
      final it = tail[i];
      final n = _normText(it.text);
      debugPrint('[HISTEND] #$i seq=${it.seq} user=${it.isUser} norm=${n.length < 24 ? n : n.substring(0, 24)}');
    }
    _newBubblePending = false;
    _notify();
  }

  // 归一化文本：去所有空白与标点，只留字母/数字/中文，用于包含式去重（partial vs 落库全文）。
  String _normText(String t) {
    try {
      return t.replaceAll(RegExp(r'[\s\p{P}\p{S}]', unicode: true), '');
    } catch (_) {
      return t.replaceAll(RegExp(r'\s+'), '');
    }
  }

  // 按 MEDIA 行切文本段并归一化（与 _emitText 同口径：保留 MEDIA 同行前缀、剥 MEDIA:path）。
  // 用于含图/文件混排的实时气泡去重：server 已把 MEDIA 拆成卡片，须逐段比对而非整串比对。
  List<String> _textSegs(String text) {
    final out = <String>[];
    for (final line in text.split('\n')) {
      final m = _mediaRe.firstMatch(line);
      final seg = m == null ? line : line.substring(0, m.start);
      final n = _normText(seg);
      if (n.isNotEmpty) out.add(n);
    }
    return out;
  }

  // 去重签名：文本精确；图片/媒体按字节长度或 url 近似（服务端重编码时图片可能去重失败）。
  String _itemSig(ChatItem it) {
    if (it.isText) return 'T:${it.isUser}:${it.text}';
    if (it.image != null) return 'IMG:${it.isUser}:${it.image!.length}';
    if (it.imageUrl.isNotEmpty) return 'IMGURL:${it.isUser}:${it.imageUrl}';
    if (it.audioUrl.isNotEmpty) return 'AUD:${it.isUser}:${it.audioUrl}';
    if (it.audio != null) return 'AUDB:${it.isUser}:${it.audio!.length}';
    if (it.videoUrl.isNotEmpty) return 'VID:${it.isUser}:${it.videoUrl}';
    if (it.isFile) return 'FILE:${it.isUser}:${it.fileUrl}';
    return '';
  }

  // 网关落库正文含字面 MEDIA:<本地绝对路径> 行（session.rs）。逐行拆：图片扩展名转网关 URL 网络图，
  // 其余 MEDIA 行剥掉避免字面残留；非 MEDIA 行累积成文本气泡。
  // IoT 设备网关端口的 /device/media（backend 走 dev_auth，带 id&token）。
  String _mediaUrl(String path) =>
      'http://$host:$port/device/media?path=${Uri.encodeComponent(path)}'
      '&id=${Uri.encodeComponent(deviceId)}&token=${Uri.encodeComponent(token)}';

  // 对外：供渲染层把实时正文里的 MEDIA 行转网关 URL。
  String mediaUrl(String path) => _mediaUrl(path);
}
