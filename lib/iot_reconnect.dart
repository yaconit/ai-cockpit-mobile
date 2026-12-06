part of 'iot_device_client.dart';

// IotDeviceClient 的重连/在线保障（强制重连去抖 + 发图前确保在线）。
// 拆出仅为控制主文件行数，行为与对外接口不变。
extension IotReconnect on IotDeviceClient {
  // 探活：连上后每 5s 查 lastRxMs，超 20s 无任何下行（网关每 15s 推 ping）= 半开死（onDone 不触发），
  // 主动关 ws 走 _onClosed 重连。不能只靠 onDone。
  void _startProbe() {
    _probeTimer?.cancel();
    _probeTimer = Timer.periodic(const Duration(seconds: 5), (_) {
      if (_disposed || state != ConnState.online) return;
      final now = DateTime.now().millisecondsSinceEpoch;
      if (now - lastRxMs > 20000) {
        debugPrint('[NETSW] probe: no downstream >20s, half-open dead, force reconnect');
        _probeTimer?.cancel();
        _onClosed();
      }
    });
  }

  // 强制重连：state 卡 online 但 socket 半开死时，connect() 会被幂等判断拦下。
  // 先置 offline + 关旧 ws，再 connect（此时不被拦），轮询等 online。
  Future<bool> _forceReconnectAndWait({Duration timeout = const Duration(seconds: 8)}) async {
    // 去抖：已有重连在途（connecting）时不重复发起，直接轮询等它 online。
    if (state == ConnState.connecting) {
      final dl0 = DateTime.now().add(timeout);
      while (DateTime.now().isBefore(dl0)) {
        if (state == ConnState.online) return true;
        if (state != ConnState.connecting) break; // 那个重连失败了，落到下面自己重发
        await Future.delayed(const Duration(milliseconds: 300));
      }
      if (state == ConnState.online) return true;
    }
    _reconnectTimer?.cancel();
    try { await _ws?.sink.close(); } catch (_) {}
    await _sub?.cancel();
    _sub = null;
    _ws = null;
    state = ConnState.offline;
    _notify();
    connect();
    final deadline = DateTime.now().add(timeout);
    while (DateTime.now().isBefore(deadline)) {
      if (state == ConnState.online) return true;
      await Future.delayed(const Duration(milliseconds: 300));
    }
    return state == ConnState.online;
  }

  // 确保 WS 已 online：拍照/相册拉起系统相机时 App 进后台会断连，回前台重连是异步的，
  // 不等待就会在 offline/connecting 时发图被丢。触发重连（connect 幂等）+ 轮询等 online 带超时。
  Future<bool> _ensureOnline({Duration timeout = const Duration(seconds: 8)}) async {
    if (state == ConnState.online) return true;
    if (deviceId.isEmpty || host.isEmpty) return false;
    connect();
    final deadline = DateTime.now().add(timeout);
    while (DateTime.now().isBefore(deadline)) {
      if (state == ConnState.online) return true;
      await Future.delayed(const Duration(milliseconds: 300));
    }
    return state == ConnState.online;
  }
}
