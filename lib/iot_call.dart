part of 'iot_device_client.dart';

// 通话状态监听：原生 EventChannel com.cockpit/cockpit/call_events 推 {state: idle/ringing/offhook}。
// 仅监听状态，不含通话音频（系统禁止第三方访问通话音频流）。
extension IotCall on IotDeviceClient {
  static const _callEvents = EventChannel('com.cockpit/cockpit/call_events');

  void _startCallMonitor() {
    if (_callSub != null) return;
    _callSub = _callEvents.receiveBroadcastStream().listen((e) {
      if (e is Map) {
        final s = (e['state'] as String?) ?? 'idle';
        if (s != callState) {
          callState = s;
          _notify();
        }
      }
    }, onError: (_) {});
  }
}
