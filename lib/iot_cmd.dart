part of 'iot_device_client.dart';

// 下行 cmd 帧处理（从主文件拆出）：think/volume/state/compacting/exit + 设备能力
// （send_sms/dial/list_sms + phone_* 无障碍操控）。执行后回 ack（detail 透传给 AI）。
extension IotCmd on IotDeviceClient {
  Future<void> _handleCmd(Map<String, dynamic> v) async {
    final id = v['id'] as String? ?? '';
    final op = v['op'] as String? ?? '';
    final args = (v['args'] as Map?)?.cast<String, dynamic>() ?? {};
    bool ok = true;
    dynamic detail;
    switch (op) {
      case 'think':
        final on = (args['on'] as num?)?.toInt() == 1;
        thinking = on;
        _notify();
        break;
      case 'volume':
        volume = (args['level'] as num?)?.toInt() ?? volume;
        _notify();
        break;
      case 'state':
        detail = {'caps': caps, 'volume': volume, 'thinking': thinking};
        break;
      case 'compacting':
        final on = (v['on'] as bool?) ?? false;
        if (compacting != on) { compacting = on; _notify(); }
        break;
      case 'exit':
        _endUtterance();
        break;
      case 'send_sms': {
        final number = (args['number'] as String?)?.trim() ?? '';
        final body = (args['body'] as String?) ?? '';
        if (number.isEmpty) {
          ok = false; detail = 'empty number';
        } else {
          final sp = await SharedPreferences.getInstance();
          final subId = sp.getInt('ckmob_sim_sub_id') ?? -1;
          try {
            final ch = const MethodChannel('com.cockpit/cockpit/sim');
            await ch.invokeMethod('smsWithSim', {'number': number, 'body': body, 'subId': subId});
            detail = 'sent';
          } catch (e) {
            ok = false; detail = 'sms_failed: $e';
          }
        }
        break;
      }
      case 'dial': {
        final number = (args['number'] as String?)?.trim() ?? '';
        if (number.isEmpty) {
          ok = false; detail = 'empty number';
        } else {
          final sp = await SharedPreferences.getInstance();
          final subId = sp.getInt('ckmob_sim_sub_id') ?? -1;
          try {
            final ch = const MethodChannel('com.cockpit/cockpit/sim');
            await ch.invokeMethod('dialWithSim', {'number': number, 'subId': subId});
            detail = 'dialed';
          } catch (e) {
            ok = false; detail = 'dial_failed: $e';
          }
        }
        break;
      }
      case 'list_sms': {
        final unreadOnly = (args['unreadOnly'] as bool?) ?? false;
        final limit = (args['limit'] as num?)?.toInt() ?? 30;
        try {
          final ch = const MethodChannel('com.cockpit/cockpit/sim');
          final res = await ch.invokeMethod<List<dynamic>>('listSms', {'unreadOnly': unreadOnly, 'limit': limit});
          detail = res ?? const [];
        } catch (e) {
          ok = false; detail = 'list_sms_failed: $e';
        }
        break;
      }
      case 'list_contacts': {
        try {
          final ch = const MethodChannel('com.cockpit/cockpit/sim');
          final res = await ch.invokeMethod<List<dynamic>>('listContacts', {'limit': (args['limit'] as num?)?.toInt() ?? 200});
          detail = res ?? const [];
        } catch (e) {
          ok = false; detail = 'list_contacts_failed: $e';
        }
        break;
      }
      case 'upsert_contact': {
        final name = (args['name'] as String?)?.trim() ?? '';
        final number = (args['number'] as String?)?.trim() ?? '';
        final cid = (args['contactId'] as num?)?.toInt() ?? -1;
        if (name.isEmpty && number.isEmpty) {
          ok = false; detail = 'empty name and number';
        } else {
          try {
            final ch = const MethodChannel('com.cockpit/cockpit/sim');
            final res = await ch.invokeMethod<Map<dynamic, dynamic>>(
                'upsertContact', {'contactId': cid, 'name': name, 'number': number});
            detail = res ?? const {};
            ok = (res?['ok'] as bool?) ?? false;
          } catch (e) {
            ok = false; detail = 'upsert_contact_failed: $e';
          }
        }
        break;
      }
      case 'delete_contact': {
        final cid = (args['contactId'] as num?)?.toInt() ?? -1;
        if (cid < 0) {
          ok = false; detail = 'invalid contactId';
        } else {
          try {
            final ch = const MethodChannel('com.cockpit/cockpit/sim');
            final res = await ch.invokeMethod<Map<dynamic, dynamic>>('deleteContact', {'contactId': cid});
            detail = res ?? const {};
            ok = (res?['ok'] as bool?) ?? false;
          } catch (e) {
            ok = false; detail = 'delete_contact_failed: $e';
          }
        }
        break;
      }
      case 'phone_dump': {
        try {
          final ch = const MethodChannel('com.cockpit/cockpit/phone');
          final res = await ch.invokeMethod<List<dynamic>>('dump', {'maxNodes': (args['maxNodes'] as num?)?.toInt() ?? 200});
          detail = res ?? const [];
        } catch (e) {
          ok = false; detail = 'phone_dump_failed: $e';
        }
        break;
      }
      case 'phone_tap': {
        try {
          final ch = const MethodChannel('com.cockpit/cockpit/phone');
          await ch.invokeMethod('tap', {'x': (args['x'] as num).toInt(), 'y': (args['y'] as num).toInt()});
          detail = 'tapped';
        } catch (e) {
          ok = false; detail = 'phone_tap_failed: $e';
        }
        break;
      }
      case 'phone_swipe': {
        try {
          final ch = const MethodChannel('com.cockpit/cockpit/phone');
          await ch.invokeMethod('swipe', {
            'x1': (args['x1'] as num).toInt(), 'y1': (args['y1'] as num).toInt(),
            'x2': (args['x2'] as num).toInt(), 'y2': (args['y2'] as num).toInt(),
            'durationMs': (args['durationMs'] as num?)?.toInt() ?? 300,
          });
          detail = 'swiped';
        } catch (e) {
          ok = false; detail = 'phone_swipe_failed: $e';
        }
        break;
      }
      case 'phone_input': {
        try {
          final ch = const MethodChannel('com.cockpit/cockpit/phone');
          await ch.invokeMethod('input', {'text': (args['text'] as String?) ?? ''});
          detail = 'input';
        } catch (e) {
          ok = false; detail = 'phone_input_failed: $e';
        }
        break;
      }
      case 'phone_key': {
        final key = (args['key'] as String?) ?? '';
        try {
          final ch = const MethodChannel('com.cockpit/cockpit/phone');
          final m = {'back': 'back', 'home': 'home', 'recents': 'recents'}[key];
          if (m == null) {
            ok = false; detail = 'unknown key $key';
          } else {
            await ch.invokeMethod(m);
            detail = key;
          }
        } catch (e) {
          ok = false; detail = 'phone_key_failed: $e';
        }
        break;
      }
      case 'phone_launch': {
        try {
          final ch = const MethodChannel('com.cockpit/cockpit/phone');
          await ch.invokeMethod('launchApp', {'pkg': (args['pkg'] as String?) ?? ''});
          detail = 'launched';
        } catch (e) {
          ok = false; detail = 'phone_launch_failed: $e';
        }
        break;
      }
      case 'phone_screencap':
      case 'phone_screenshot': {
        try {
          final ch = const MethodChannel('com.cockpit/cockpit/phone');
          var ready = await ch.invokeMethod<bool>('captureReady') ?? false;
          if (!ready) {
            // 首次：触发系统「立即开始录屏」框，用户点完才返回。
            await ch.invokeMethod<bool>('requestCapture');
            ready = await ch.invokeMethod<bool>('captureReady') ?? false;
          }
          if (!ready) {
            ok = false; detail = 'screenshot_failed: capture not authorized';
          } else {
            final path = await ch.invokeMethod<String>('capture');
            if (path == null) {
              ok = false; detail = 'screenshot_failed: capture returned null';
            } else {
              final bytes = File(path).readAsBytesSync();
              final err = await sendImage(bytes);
              if (err != null) { ok = false; detail = 'screenshot_sent_failed: $err'; }
              else detail = 'screenshot sent';
            }
          }
        } catch (e) {
          ok = false; detail = 'phone_screenshot_failed: $e';
        }
        break;
      }
      case 'phone_list_notifications': {
        try {
          final ch = const MethodChannel('com.cockpit/cockpit/phone');
          final pkg = (args['pkg'] as String?) ?? '';
          final limit = (args['limit'] as num?)?.toInt() ?? 50;
          final rows = await ch.invokeMethod<List<dynamic>>('listNotifications', {'pkg': pkg, 'limit': limit});
          if (rows == null) { ok = false; detail = 'notif_off'; }
          else {
            final sb = StringBuffer();
            for (final r in rows) {
              final m = (r as Map).cast<String, dynamic>();
              sb.write('[${m['pkg']}] ${m['title']}: ${m['text']}\n');
            }
            detail = sb.toString();
          }
        } catch (e) {
          ok = false; detail = 'phone_list_notifications_failed: $e';
        }
        break;
      }
      default:
        ok = false;
        detail = 'unsupported op $op';
    }
    _send({'t': 'ack', 'id': id, 'ok': ok, 'detail': detail});
  }
}
