import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:permission_handler/permission_handler.dart';

// 系统通知封装：AI 员工一轮完成时，App 在后台则发系统通知，点击拉起 App。
class NotifService {
  NotifService._();
  static final NotifService instance = NotifService._();

  final FlutterLocalNotificationsPlugin _plugin = FlutterLocalNotificationsPlugin();
  bool _ready = false;

  static const String _channelId = 'cockpit_agent_done';

  // 通知点击回调：payload=agentId|sessionId|sessionKey（以 | 分隔，后两段可为空），
  // 由 HomeShell 注册，点通知按 sessionId 精确打开对应会话（跨项目不串、历史完整）。
  void Function(String payload)? onOpenAgent;

  Future<void> init() async {
    if (_ready) return;
    // Android 13+ 发通知需运行时授权 POST_NOTIFICATIONS。
    await Permission.notification.request();
    const android = AndroidInitializationSettings('@mipmap/ic_launcher');
    const settings = InitializationSettings(android: android);
    await _plugin.initialize(settings, onDidReceiveNotificationResponse: (resp) {
      final p = resp.payload;
      if (p != null && p.isNotEmpty) onOpenAgent?.call(p);
    });
    final androidPlugin = _plugin.resolvePlatformSpecificImplementation<
        AndroidFlutterLocalNotificationsPlugin>();
    await androidPlugin?.createNotificationChannel(const AndroidNotificationChannel(
      _channelId,
      '员工完成提醒',
      description: 'AI 员工完成任务时的系统通知',
      importance: Importance.high,
    ));
    _ready = true;
  }

  Future<void> showDone(String title, String body, {String agentId = '', String sessionId = '', String sessionKey = '', String project = ''}) async {
    if (!_ready) await init();
    final android = AndroidNotificationDetails(
      _channelId,
      '员工完成提醒',
      channelDescription: 'AI 员工完成任务时的系统通知',
      importance: Importance.high,
      priority: Priority.high,
    );
    await _plugin.show(
      DateTime.now().millisecondsSinceEpoch.remainder(100000),
      title,
      body,
      NotificationDetails(android: android),
      payload: [agentId, sessionId, sessionKey, project].join('|'),
    );
  }
}
