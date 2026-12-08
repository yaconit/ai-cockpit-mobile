import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'p2p_tunnel.dart';
import 'site_auth.dart';

/// 隧道异常（去业务化后仅本地连接失败用，无 cockpit-site 调用）。
class TunnelApiException implements Exception {
  const TunnelApiException(this.message, {this.code = '', this.status = 0});
  final String message;
  final String code;
  final int status;
  @override
  String toString() => code.isEmpty ? message : '$code: $message';
}

/// 手机侧隧道编排（去业务化，arch-tunnel-unified-debusiness）。
/// 唯一路径 = 用户自填 controlUrl + authKey（Keystore）。cockpit-site 完全退出隧道链路。
///
/// 不变式：
/// - R16：手机同一时刻只在一个 tailnet。activeOwnerId 持久化，切 owner 必须 stop→重登。
/// - R21：tsnet state 按 ownerId 分目录（原生按 ownerId 拼），不共用。
class TunnelSession {
  TunnelSession({P2pTunnel? p2p}) : p2p = p2p ?? P2pTunnel() {
    auth = SiteAuth();
  }

  late final SiteAuth auth;
  final P2pTunnel p2p;

  static const _spActiveOwner = 'tunnel_active_owner';
  // 固定 ownerId（单控制面单 tailnet，tsnet stateDir 按此分目录）。
  static const _selfHostOwner = 'selfhost';

  // 本地回环转发端口（主进程连 127.0.0.1:此端口即达 :vpn 里的 tsnet Dial）。
  static const int localPort = 31003;

  Future<String> activeOwner() async {
    final sp = await SharedPreferences.getInstance();
    return sp.getString(_spActiveOwner) ?? '';
  }

  // 清自配隧道凭证 + 退 tsnet + 删 tsnet stateDir（防旧登录身份被免 key 复用，下次扫码才用新 key 重注册）。
  Future<void> clearSelfHost() async {
    await auth.clearSelfHostCreds();
    await auth.clearSelfGatewayAddr();
    await p2p.stop();
    await p2p.clearState(_selfHostOwner);
    final sp = await SharedPreferences.getInstance();
    await sp.remove(_spActiveOwner);
  }

  // 统一隧道连接：读用户填的 controlUrl/authKey（Keystore），target=网关连接地址(ip:port)。
  // 成功返回 (127.0.0.1, localPort)。
  Future<(String, int)> connect(String target) async {
    debugPrint('[TUNNEL] session.connect enter target=$target');
    final (controlUrl, authKey) = await auth.selfHostCreds();
    if (controlUrl.isEmpty) {
      throw const TunnelApiException('未配置隧道控制面', code: 'NO_CONTROL_URL');
    }
    if (target.isEmpty) {
      throw const TunnelApiException('未填网关地址(ip:port)', code: 'NO_GATEWAY_ADDR');
    }
    final needRelogin = !p2p.isUp || p2p.target != target;
    debugPrint('[TUNNEL] session.connect controlUrl=$controlUrl target=$target isUp=${p2p.isUp} p2pTarget=${p2p.target} needRelogin=$needRelogin');
    if (needRelogin) {
      await p2p.stop();
      final ok = await p2p.start(
        loginServer: controlUrl,
        authKey: authKey,
        ownerId: _selfHostOwner,
        target: target,
        localPort: localPort,
      );
      debugPrint('[TUNNEL] session.connect p2p.start ok=$ok');
      if (!ok) {
        throw const TunnelApiException('入网失败', code: 'START_FAILED');
      }
      final sp = await SharedPreferences.getInstance();
      await sp.setString(_spActiveOwner, _selfHostOwner);
    }
    return ('127.0.0.1', localPort);
  }

  // LAN 可达时退 tsnet（省流量/省电）：只 stop 进程，保留凭证与 stateDir，下次切网（WiFi↔5G）免重注册。
  Future<void> stopTunnel() async {
    if (!p2p.isUp) return;
    await p2p.stop();
    debugPrint('[TUNNEL] stopTunnel: tsnet stopped (LAN reachable)');
  }
}
