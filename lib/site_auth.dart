import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// 手机侧凭证存储（去业务化，纯 Keystore / EncryptedSharedPreferences）。
/// 两类凭证：
/// - 自配隧道 controlUrl + authKey（扫码预填下发，authKey 必须加密存）。
/// - 网关本地 id + token（配网码下发，ws/HTTP 鉴权用，必须加密存）。
class SiteAuth {
  SiteAuth();

  static const _skSelfControlUrl = 'ckmob_self_control_url';
  static const _skSelfAuthKey = 'ckmob_self_auth_key';
  static const _skSelfGatewayAddr = 'ckmob_self_gateway_addr';
  static const _skDeviceId = 'ckmob_device_id';
  static const _skDeviceToken = 'ckmob_device_token';

  static const _storage = FlutterSecureStorage(
    aOptions: AndroidOptions(encryptedSharedPreferences: true),
  );

  // ---- 自配隧道控制面（用户自带 headscale/Tailscale）----
  Future<(String, String)> selfHostCreds() async {
    final url = await _storage.read(key: _skSelfControlUrl) ?? '';
    final key = await _storage.read(key: _skSelfAuthKey) ?? '';
    return (url, key);
  }

  Future<void> setSelfHostCreds(String controlUrl, String authKey) async {
    await _storage.write(key: _skSelfControlUrl, value: controlUrl);
    await _storage.write(key: _skSelfAuthKey, value: authKey);
  }

  Future<void> clearSelfHostCreds() async {
    await _storage.delete(key: _skSelfControlUrl);
    await _storage.delete(key: _skSelfAuthKey);
  }

  // 网关自身 tailnet ip:port（配网码 tgw 下发）= 隧道 Dial 的 target。
  Future<String> selfGatewayAddr() async => await _storage.read(key: _skSelfGatewayAddr) ?? '';

  Future<void> setSelfGatewayAddr(String addr) async {
    await _storage.write(key: _skSelfGatewayAddr, value: addr);
  }

  Future<void> clearSelfGatewayAddr() async {
    await _storage.delete(key: _skSelfGatewayAddr);
  }

  // ---- 网关本地 id + token（ws/HTTP 鉴权，配网码下发）----
  Future<(String, String)> deviceCreds() async {
    final id = await _storage.read(key: _skDeviceId) ?? '';
    final tk = await _storage.read(key: _skDeviceToken) ?? '';
    return (id, tk);
  }

  Future<void> setDeviceCreds(String id, String token) async {
    await _storage.write(key: _skDeviceId, value: id);
    await _storage.write(key: _skDeviceToken, value: token);
  }
}
