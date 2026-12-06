import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// 内置 P2P 组网（tsnet 经 gomobile bind 成 Android AAR）的原生控制代理（Dart 侧）。
///
/// 仅代理 :vpn 进程里 tsnet 的起停与本地回环转发器，不做任何编排（编排在
/// TunnelSession）。authKey 由调用方内存传入、不入任何持久化存储（I2）；
/// tsnet state 按 owner 分目录，由原生按 ownerId 拼 <filesDir>/tsnet/<ownerId>/（R21）。
class P2pTunnel {
  P2pTunnel({MethodChannel? channel})
      : _ch = channel ?? const MethodChannel('com.cockpit/cockpit/tsnet');

  final MethodChannel _ch;

  bool _up = false;
  int _forwardPort = 0;
  String _target = '';

  bool get isUp => _up;
  int get forwardPort => _forwardPort;
  String get target => _target;

  /// 登录 Headscale 并入网。authKey 内存传入（不持久化）；ownerId 决定原生 stateDir 分目录。
  /// target 非空时原生 up OK 后起本地回环转发器监听 localPort。
  Future<bool> start({
    required String loginServer,
    required String authKey,
    required String ownerId,
    String hostname = 'cockpit-mobile',
    String target = '',
    int localPort = 0,
  }) async {
    debugPrint('[TUNNEL] p2p.start invokeMethod loginServer=$loginServer ownerId=$ownerId target=$target localPort=$localPort authKeyLen=${authKey.length}');
    try {
      // 长时间后台后 tsnet 隧道被 MIUI 挂起、控制面/DERP 连接被 OS 回收，回前台重连时 :vpn 进程
      // 入网握手可能永不返回，会卡死上层 _connect（_connecting 恒 true、界面永久卡 connecting）。
      // 加超时兜底：到点判入网失败返回 false，让 _connect 能结束并复位 _connecting。
      final r = await _ch.invokeMethod<bool>('start', {
        'loginServer': loginServer,
        'authKey': authKey,
        'ownerId': ownerId,
        'hostname': hostname,
        'target': target,
        'localPort': localPort,
      }).timeout(const Duration(seconds: 20));
      debugPrint('[TUNNEL] p2p.start invokeMethod returned=$r');
      _up = true;
      if (target.isNotEmpty && localPort != 0) {
        _forwardPort = localPort;
        _target = target;
      }
      return true;
    } on PlatformException catch (e) {
      debugPrint('[TUNNEL] p2p.start PlatformException code=${e.code} msg=${e.message}');
      _up = false;
      return false;
    } catch (e) {
      debugPrint('[TUNNEL] p2p.start timeout/UNEXPECTED error=$e');
      _up = false;
      return false;
    }
  }

  Future<void> stop() async {
    try {
      await _ch.invokeMethod('stop').timeout(const Duration(seconds: 8));
    } on PlatformException {
      // 原生未就绪时忽略
    } catch (_) {
      // 超时/原生挂起：忽略，让上层继续重建
    }
    _up = false;
    _forwardPort = 0;
    _target = '';
  }

  /// 该 owner 的 tsnet stateDir 是否已有有效 state（原生按 ownerId 拼目录后判断）。
  Future<bool> hasState(String ownerId) async {
    if (ownerId.isEmpty) return false;
    try {
      return await _ch.invokeMethod<bool>('hasState', {'ownerId': ownerId}) ?? false;
    } on PlatformException {
      return false;
    }
  }

  /// 删除该 owner 的 tsnet stateDir（解绑时调用，§2.7.1）。
  Future<void> clearState(String ownerId) async {
    if (ownerId.isEmpty) return;
    try {
      await _ch.invokeMethod('clearState', {'ownerId': ownerId});
    } on PlatformException {
      // 忽略
    }
  }
}
