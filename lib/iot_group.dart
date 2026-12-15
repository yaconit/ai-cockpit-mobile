part of 'iot_device_client.dart';

// 群聊：订阅群（group_subscribe）、发群文本（group_text）、收群消息（group_msg 帧去重累积）。
// 群历史由群聊页调 AgentApi.groupHistory 直接填进 groupItems，本 client 只管 ws 订阅/发/收实时帧。
extension IotGroup on IotDeviceClient {
  // 订阅某单聊会话：上报该会话 key + sessionId（session_subscribe），core 据此定位发消息落点与实时流转推。
  // 打开普通/心跳/任务会话时都调。key 空=退回默认（agent:main）。sessionId 非空=按会话行精确定位
  // （全部项目模式下同名 key 跨项目歧义，靠 sessionId 区分）。
  void subscribeSession(String sessionKey, {String sessionId = ''}) {
    if (_subscribedSessionKey == sessionKey && _subscribedSessionId == sessionId) return;
    _subscribedSessionKey = sessionKey;
    _subscribedSessionId = sessionId;
    debugPrint('[SUB] key=$sessionKey sid=$sessionId');
    _send({'t': 'session_subscribe', 'sessionKey': sessionKey, 'sessionId': sessionId});
  }

  // 订阅某群：退订旧的再订新的，清空群流。打开/切换群时调。
  void subscribeGroup(int groupId) {
    if (_subscribedGroupId == groupId) return;
    if (_subscribedGroupId != 0) {
      _send({'t': 'group_subscribe', 'groupId': _subscribedGroupId, 'on': false});
    }
    _subscribedGroupId = groupId;
    groupItems.clear();
    _send({'t': 'group_subscribe', 'groupId': groupId, 'on': true});
  }

  void unsubscribeGroup() {
    if (_subscribedGroupId == 0) return;
    _send({'t': 'group_subscribe', 'groupId': _subscribedGroupId, 'on': false});
    _subscribedGroupId = 0;
  }

  // 发群文本：本地先加 user 气泡（seq=-1），再上行 group_text。回推的同内容 user 帧按内容去重。
  void sendGroupText(int groupId, String text) {
    final t = text.trim();
    if (t.isEmpty) return;
    final it = ChatItem.text(t, isUser: true);
    it.senderName = '我';
    groupItems.add(it);
    if (groupItems.length > 200) groupItems.removeAt(0);
    _send({'t': 'group_text', 'groupId': groupId, 'text': t});
    _notify();
  }

  // 发群图：本地先加 user 图片气泡到 groupItems，再发裸 JPEG（网关按 cur_group 归属）。
  // 复用单聊 sendImage 的半开重连兑底。回推的 group_msg(MEDIA:) 按内容去重不重复显示。
  Future<String?> sendGroupImage(Uint8List jpeg) async {
    if (!await _ensureOnline()) return '连接未就绪，发送失败';
    final it = ChatItem.image(jpeg, isUser: true);
    it.senderName = '我';
    groupItems.add(it);
    if (groupItems.length > 200) groupItems.removeAt(0);
    _notify();
    try {
      _ws?.sink.add(jpeg);
    } catch (e) {
      if (!await _forceReconnectAndWait()) return '连接已断，重连失败，请重试';
      try {
        _ws?.sink.add(jpeg);
      } catch (_) {
        return '发送失败，请重试';
      }
    }
    return null;
  }

  // 收群消息帧：只处理当前订阅群；按 seq 去重；user 回推按内容去重本地未落库气泡。
  void _onGroupMsg(Map<String, dynamic> v) {
    final gid = (v['groupId'] as num?)?.toInt() ?? -1;
    if (gid != _subscribedGroupId) return;
    final text = (v['text'] as String?)?.trim() ?? '';
    if (text.isEmpty) return;
    final seq = (v['seq'] as num?)?.toInt() ?? -1;
    final senderType = (v['senderType'] as String?)?.trim() ?? '';
    final senderName = (v['senderName'] as String?)?.trim() ?? '';
    final isUser = senderType == 'user';
    // seq 去重：已有同 seq 直接跳过。
    if (seq >= 0 && groupItems.any((e) => e.seq == seq)) return;
    // user 回推去重：本地 sendGroupText/sendGroupImage 加的 seq=-1 气泡。
    // 文字按内容相等；发图回推 content=MEDIA:<path>，本地是 image 气泡（text 空），按 image!=null 匹配回填 seq。
    if (isUser) {
      for (final e in groupItems) {
        if (e.seq == -1 && e.isUser &&
            (e.text == text || (text.startsWith('MEDIA:') && e.image != null))) {
          e.seq = seq;
          _notify();
          return;
        }
      }
    }
    final it = ChatItem.text(text, isUser: isUser);
    it.seq = seq;
    it.senderName = senderName;
    it.senderId = (v['senderId'] ?? '').toString();
    groupItems.add(it);
    if (groupItems.length > 200) groupItems.removeAt(0);
    _notify();
  }
}
