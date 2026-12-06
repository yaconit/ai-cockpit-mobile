/// 网关设备 ws 地址：鉴权统一走网关本地 id+token（配网码下发，存 Keystore），
/// 与局域网直连同一套，不再有 wsToken 委托分支。
String buildDeviceWsUrl({
  required String host,
  required int port,
  required String id,
  required String token,
}) {
  return 'ws://$host:$port/device/ws?id=$id&token=${Uri.encodeQueryComponent(token)}';
}
