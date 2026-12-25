import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 多网关档案：手机端可保存多台 PC（网关）的完整配网凭证，设置页「切换网关」选哪台就连哪台。
/// 同一时刻仍只连一台（切换=把该档案的凭证写回「当前生效」单套键并重连），不能并行。
/// 档案整份存加密库（含 token/authKey）；「当前生效」仍走原有单套键（sp host/port/id/token + Keystore tcu/tak/tgw），连接逻辑不改。
class GatewayProfile {
  GatewayProfile({
    required this.label,
    required this.host,
    required this.port,
    required this.deviceId,
    required this.token,
    this.controlUrl = '',
    this.authKey = '',
    this.gatewayAddr = '',
  });

  // 展示名：默认 host:port（配网码里的网关地址），可区分不同 PC。
  String label;
  final String host;
  final String port;
  final String deviceId;
  final String token;
  // 自配隧道三件套（扫码 tcu/tak/tgw）。LAN-only 码为空。
  final String controlUrl;
  final String authKey;
  final String gatewayAddr;

  bool get hasTunnel => controlUrl.isNotEmpty && authKey.isNotEmpty;

  // 去重键：按「网关」区分。主键 = 配网码里的局域网地址 host:port（每次扫码现读、每台 PC 必不同）；
  // 不用 gatewayAddr(tgw)——它从 Keystore 读，扫不带 tgw 的码时会残留上一台的旧值导致误合并。
  String get key => host.isNotEmpty ? '$host:$port' : (gatewayAddr.isNotEmpty ? gatewayAddr : deviceId);

  Map<String, dynamic> toJson() => {
        'label': label,
        'host': host,
        'port': port,
        'deviceId': deviceId,
        'token': token,
        'controlUrl': controlUrl,
        'authKey': authKey,
        'gatewayAddr': gatewayAddr,
      };

  static GatewayProfile fromJson(Map<String, dynamic> v) => GatewayProfile(
        label: (v['label'] ?? '').toString(),
        host: (v['host'] ?? '').toString(),
        port: (v['port'] ?? '').toString(),
        deviceId: (v['deviceId'] ?? '').toString(),
        token: (v['token'] ?? '').toString(),
        controlUrl: (v['controlUrl'] ?? '').toString(),
        authKey: (v['authKey'] ?? '').toString(),
        gatewayAddr: (v['gatewayAddr'] ?? '').toString(),
      );
}

class GatewayProfiles {
  GatewayProfiles();

  static const _skProfiles = 'ckmob_gateway_profiles';
  static const _storage = FlutterSecureStorage(
    aOptions: AndroidOptions(encryptedSharedPreferences: true),
  );

  Future<List<GatewayProfile>> load() async {
    final raw = await _storage.read(key: _skProfiles);
    if (raw == null || raw.isEmpty) return [];
    try {
      final arr = jsonDecode(raw) as List;
      return arr.map((e) => GatewayProfile.fromJson((e as Map).cast<String, dynamic>())).toList();
    } catch (_) {
      return [];
    }
  }

  Future<void> _saveAll(List<GatewayProfile> list) async {
    await _storage.write(key: _skProfiles, value: jsonEncode(list.map((p) => p.toJson()).toList()));
  }

  // 存一份档案：同 key 覆盖，否则追加。返回档案数。
  Future<int> upsert(GatewayProfile p) async {
    final list = await load();
    final i = list.indexWhere((e) => e.key == p.key);
    if (i >= 0) {
      list[i] = p;
    } else {
      list.add(p);
    }
    await _saveAll(list);
    return list.length;
  }

  Future<void> remove(String key) async {
    final list = await load();
    list.removeWhere((e) => e.key == key);
    await _saveAll(list);
  }
}

/// 读取「当前生效」单套凭证（与 main.dart _load / site_auth 同源），用于扫码后快照成档案。
Future<GatewayProfile> captureActiveProfile() async {
  final sp = await SharedPreferences.getInstance();
  const stor = FlutterSecureStorage(aOptions: AndroidOptions(encryptedSharedPreferences: true));
  final ctl = await stor.read(key: 'ckmob_self_control_url') ?? '';
  final tak = await stor.read(key: 'ckmob_self_auth_key') ?? '';
  final tgw = await stor.read(key: 'ckmob_self_gateway_addr') ?? '';
  final host = sp.getString('host') ?? '';
  final port = sp.getString('port') ?? '31003';
  final id = sp.getString('id') ?? '';
  final token = sp.getString('token') ?? '';
  return GatewayProfile(
    label: '$host:$port',
    host: host,
    port: port,
    deviceId: id,
    token: token,
    controlUrl: ctl,
    authKey: tak,
    gatewayAddr: tgw,
  );
}

/// 把某档案写回「当前生效」单套键（切换后走原有 _connect 即可连上）。
Future<void> applyProfile(GatewayProfile p) async {
  final sp = await SharedPreferences.getInstance();
  await sp.setString('host', p.host);
  await sp.setString('port', p.port);
  await sp.setString('id', p.deviceId);
  await sp.setString('token', p.token);
  const stor = FlutterSecureStorage(aOptions: AndroidOptions(encryptedSharedPreferences: true));
  if (p.hasTunnel) {
    await stor.write(key: 'ckmob_self_control_url', value: p.controlUrl);
    await stor.write(key: 'ckmob_self_auth_key', value: p.authKey);
    await stor.write(key: 'ckmob_self_gateway_addr', value: p.gatewayAddr);
  } else {
    // 该档案是 LAN-only：清隧道键，避免连到旧网关的隧道。
    await stor.delete(key: 'ckmob_self_control_url');
    await stor.delete(key: 'ckmob_self_auth_key');
    await stor.delete(key: 'ckmob_self_gateway_addr');
  }
}
