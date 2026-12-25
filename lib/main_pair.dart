part of 'main.dart';

// 统一配网码（cockpit://iot/v2）扫码 + 隧道转发（从 main.dart 拆出）。
// 去业务化：配网 = host/port/id/token + 自配隧道 tcu/tak。无 cockpit-site claim/s=。
extension MainPair on DevicePageState {
  // 扫码：cockpit://iot[/v2]?host=&port=&id=&token=[&tcu=&tak=&tgw=]
  // 先落 LAN 凭证，再按 tcu/tak 预填自配隧道（Keystore），tgw=隧道 Dial 的网关 tailnet 地址。无 tcu/tak = 仅局域网。
  Future<void> _scan() async {
    if (await Permission.camera.request().isDenied) {
      if (mounted) _snack('需要相机权限才能扫码');
      return;
    }
    final res = await Navigator.of(context).push<String>(
      MaterialPageRoute(builder: (_) => const ScanPage()),
    );
    if (res == null || !mounted) return;
    final uri = Uri.tryParse(res);
    if (uri == null) return;
    final q = uri.queryParameters;
    if (q['host'] != null) _host.text = q['host']!;
    if (q['port'] != null) _port.text = q['port']!;
    if (q['id'] != null) _id.text = q['id']!;
    if (q['token'] != null) _token.text = q['token']!;
    // a. 先落 LAN 凭证（host/port/id/token）。
    await _save();
    setState(() => _hasPaired = true);
    // b. 自配隧道：tcu(controlUrl)/tak(authKey) 齐全 → 预填 Keystore（authKey 加密存）。
    final tcu = (q['tcu'] ?? '').trim();
    final tak = (q['tak'] ?? '').trim();
    final tgw = (q['tgw'] ?? '').trim();
    final s = _session ??= TunnelSession();
    if (tcu.isNotEmpty && tak.isNotEmpty) {
      await s.auth.setSelfHostCreds(tcu, tak);
      if (tgw.isNotEmpty) await s.auth.setSelfGatewayAddr(tgw);
      _tunnelReady = true;
      _log('scan selfhost prefilled controlUrl set tgw=$tgw');
    } else {
      // 扫不带隧道字段的码（LAN 码）= 这台设备不配隧道，清旧自配值退 tsnet（防孤儿）。
      await s.clearSelfHost();
      _tunnelReady = false;
      _log('scan no tcu/tak: LAN only');
    }
    // 多网关：扫完把当前生效凭证快照存进档案库（同 deviceId 覆盖、新增追加），供设置页切换。
    try {
      final prof = await captureActiveProfile();
      if (prof.deviceId.isNotEmpty || prof.host.isNotEmpty) {
        final n = await GatewayProfiles().upsert(prof);
        _log('scan saved gateway profile key=${prof.key} total=$n');
      }
    } catch (e) {
      _log('scan save profile FAIL $e');
    }
    await _connect();
  }

  // 隧道转发：先探 LAN 直连 host:port，不可达且有自配 controlUrl → 走隧道 Dial tgw（网关 tailnet 地址）。
  Future<(String, int)?> _p2pForward(String host, int port) async {
    final lanTarget = '$host:$port';
    _log('p2pForward lan=$lanTarget');
    // 先探直连（同局域网秒连；在外面超时/拒绝）。以 TCP 可达为准，不判网段，自愈。
    // _forceTunnel=true（隧道页手动点连接）：跳过 LAN 探测，强制走隧道。
    if (host.isNotEmpty && !_forceTunnel) {
      try {
        final sock = await Socket.connect(host, port, timeout: const Duration(milliseconds: 1500));
        await sock.close();
        _log('LAN direct OK -> $lanTarget');
        // LAN 可达：退掉常驻 tsnet（省流量/省电，消除 VPN 图标）。保留凭证，下次切网免重注册。
        await _session?.stopTunnel();
        return null; // 直连，不走隧道
      } catch (e) {
        _log('LAN direct fail -> try tunnel: $e');
      }
    }
    final s = _session ??= TunnelSession();
    final (selfUrl, _) = await s.auth.selfHostCreds();
    if (selfUrl.isEmpty) {
      // 无自配隧道：LAN 直连已探失败 → 放弃。
      _log('p2pForward no selfhost controlUrl: abort (LAN only)');
      return null;
    }
    // 隧道 Dial target = tgw（网关 tailnet ip:port）；缺 tgw 退回 host:port。
    final tgw = await s.auth.selfGatewayAddr();
    final target = tgw.isNotEmpty ? tgw : lanTarget;
    try {
      final result = await s.connect(target);
      _log('tunnel connect ok -> $result (target=$target)');
      debugPrint('[NETSW] tunnel fwd = $result (target=$target)');
      // s.connect 返回时 tsnet 可能尚未真正入网（DERP 握手未完），本地转发端口未 listen，
      // 此时 ws 连它会 errno=111 refused 反复重试。轮询探测端口真正可连再返回，消除抖动。
      final (fh, fp) = result;
      for (var i = 0; i < 20; i++) {
        try {
          final sock = await Socket.connect(fh, fp, timeout: const Duration(milliseconds: 800));
          await sock.close();
          _log('tunnel fwd port ready after $i probes');
          break;
        } catch (_) {
          await Future.delayed(const Duration(milliseconds: 500));
        }
      }
      return result;
    } on TunnelApiException catch (e) {
      _log('tunnel connect FAIL code=${e.code} msg=${e.message}');
      if (mounted) _snack('隧道：${e.code} ${e.message}');
      return null;
    } catch (e) {
      _log('p2pForward UNEXPECTED error=$e');
      return null;
    }
  }
}
