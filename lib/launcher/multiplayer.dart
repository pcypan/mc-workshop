/// 联机模块：服务器列表、一键加入、局域网信息、联机配置指纹、内网穿透引导。
///
/// 纯 Dart 实现，便于单测；不引入任何第三方账号体系。
/// 服务器地址持久化在 dataDir/multiplayer.json，独立于启动器其它配置。
library;

import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';

import 'instance.dart';
import 'mod_manager.dart';

/// 一台可加入的服务器。
class MpServer {
  String name;
  String address; // host[:port]，默认端口 25565
  String note;
  String gameVersion; // 备注用的目标版本，可空
  int lastUsedMs; // epoch millis，0 表示从未使用

  MpServer({
    required this.name,
    required this.address,
    this.note = '',
    this.gameVersion = '',
    this.lastUsedMs = 0,
  });

  MpServer copy() => MpServer(
        name: name,
        address: address,
        note: note,
        gameVersion: gameVersion,
        lastUsedMs: lastUsedMs,
      );

  Map<String, dynamic> toJson() => {
        'name': name,
        'address': address,
        'note': note,
        'gameVersion': gameVersion,
        'lastUsedMs': lastUsedMs,
      };

  factory MpServer.fromJson(Map<String, dynamic> j) => MpServer(
        name: (j['name'] as String?) ?? '',
        address: (j['address'] as String?) ?? '',
        note: (j['note'] as String?) ?? '',
        gameVersion: (j['gameVersion'] as String?) ?? '',
        lastUsedMs: (j['lastUsedMs'] as num?)?.toInt() ?? 0,
      );
}

/// 服务器列表持久化。
class MpServerStore {
  final String path;
  final List<MpServer> servers = [];

  MpServerStore(this.path);

  factory MpServerStore.load(String dataDir) {
    final store = MpServerStore(
      '$dataDir${Platform.pathSeparator}multiplayer.json',
    );
    try {
      final f = File(store.path);
      if (f.existsSync()) {
        final j = jsonDecode(f.readAsStringSync());
        if (j is List) {
          for (final e in j) {
            if (e is Map) {
              store.servers.add(
                MpServer.fromJson(Map<String, dynamic>.from(e)),
              );
            }
          }
        }
      }
    } catch (_) {}
    return store;
  }

  void save() {
    try {
      File(path).parent.createSync(recursive: true);
      File(path).writeAsStringSync(
        const JsonEncoder.withIndent('  ').convert(
              servers.map((s) => s.toJson()).toList(),
            ),
      );
    } catch (_) {}
  }

  /// 规范化地址：去协议头、去路径、补默认端口的判定由调用方做。
  /// 只保留 host[:port]，避免用户粘贴 `https://.../x` 导致参数非法。
  static String normalizeAddress(String raw) {
    var s = raw.trim();
    s = s.replaceFirst(RegExp(r'^[a-zA-Z][a-zA-Z0-9+.-]*://'), '');
    final slash = s.indexOf(RegExp(r'[/\\?]'));
    if (slash >= 0) s = s.substring(0, slash);
    return s.trim();
  }

  /// 地址基本合法性：非空、无空白、host[:port] 且端口是 1-65535。
  static String? validateAddress(String addr) {
    if (addr.isEmpty) return '地址不能为空';
    if (addr.contains(RegExp(r'\s'))) return '地址不能包含空格';
    final parts = addr.split(':');
    if (parts.length > 2) return '地址格式应为 主机 或 主机:端口';
    if (parts.isEmpty || parts.first.isEmpty) return '缺少主机名';
    if (parts.length == 2) {
      final port = int.tryParse(parts[1]);
      if (port == null || port < 1 || port > 65535) return '端口需在 1–65535 之间';
    }
    return null;
  }

  void add(MpServer s) {
    servers.insert(0, s);
    save();
  }

  void removeAt(int index) {
    if (index < 0 || index >= servers.length) return;
    servers.removeAt(index);
    save();
  }

  void touch(int index) {
    if (index < 0 || index >= servers.length) return;
    servers[index].lastUsedMs = DateTime.now().millisecondsSinceEpoch;
    // 置顶最近使用
    final s = servers.removeAt(index);
    servers.insert(0, s);
    save();
  }
}

/// 判断某个 MC 版本是否支持 quickPlayMultiplayer 启动参数（1.20.2+，20w逐步引入）。
/// 这里用保守判断：主版本 > 1.20 支持；1.20.x 仅在次版本 >= 2 支持。
///
/// 2026 起 Mojang 改用「年份.序号」命名（26.1 / 26.3 …），这类版本远比
/// 1.20.2 新，必然支持 quickPlay。旧正则只认 `1.x`，会把 26.3 判成不支持，
/// 回退到 `--server/--port` —— 实测 MC 26.3 收到该参数只会停在标题页，
/// 不会自动加入服务器，联机因此永远连不上。这里显式识别年份版本号。
bool supportsQuickPlay(String version) {
  final v = version.trim();
  // 年份版本号：26.x、27.x …（与主版本 1.x 区分）。
  final year = RegExp(r'^(\d{2,})\.').firstMatch(v);
  if (year != null) {
    return (int.tryParse(year.group(1) ?? '') ?? 0) >= 20;
  }
  final m = RegExp(r'^1\.(\d+)(?:\.(\d+))?').firstMatch(v);
  if (m == null) return false;
  final minor = int.tryParse(m.group(1) ?? '') ?? 0;
  if (minor > 20) return true;
  if (minor < 20) return false;
  final patch = int.tryParse(m.group(2) ?? '0') ?? 0;
  return patch >= 2;
}

/// 生成一键加入服务器的额外游戏参数。
/// 支持 quickPlay 时返回 `--quickPlayMultiplayer <addr>`；
/// 否则返回 `--server <host> --port <port>`（老版本传统参数，部分版本有效）。
List<String> joinGameArgs(String address, String gameVersion) {
  final addr = MpServerStore.normalizeAddress(address);
  if (addr.isEmpty) return const [];
  if (supportsQuickPlay(gameVersion)) {
    return ['--quickPlayMultiplayer', addr];
  }
  final host = addr.split(':').first;
  final port = addr.contains(':') ? addr.split(':').last : '25565';
  return ['--server', host, '--port', port];
}

/// 加入服务器前的预检结果：null = 通过；否则是给用户看的中文原因。
/// [hasInstance] 当前是否已选好可启动实例。
/// [gameVersion] 当前实例 MC 版本（空 = 未知）。
/// [offlineNickname] 当前离线账号昵称。
/// 注意：这里只做"能否启动"的前置检查，不做服务器可达性网络探测
/// （MC 服务器大多不响应普通 TCP 探测，误报率高）。
String? preflightJoin({
  required String address,
  required String gameVersion,
  required bool hasInstance,
  required String offlineNickname,
  String? serverVersion,
}) {
  final addrError = MpServerStore.validateAddress(
    MpServerStore.normalizeAddress(address),
  );
  if (addrError != null) return '服务器地址无效：$addrError';
  if (!hasInstance) return '还没有选好游戏实例，请先在「安装」里选择一个版本';

  final issues = <String>[];
  final nick = offlineNickname.trim();
  if (nick.isEmpty || nick == 'Steve') {
    issues.add('当前是默认离线昵称（Steve），建议先在设置里改成自己的昵称，避免进服重名被踢');
  }
  if (gameVersion.isNotEmpty && !supportsQuickPlay(gameVersion)) {
    issues.add('MC $gameVersion 较旧，不支持一键进服参数，将回退到传统 --server 方式（部分服无效）');
  }
  if (serverVersion != null &&
      serverVersion.isNotEmpty &&
      gameVersion.isNotEmpty &&
      serverVersion.trim() != gameVersion) {
    issues.add('版本可能不一致：服务器记录 $serverVersion，当前 $gameVersion，模组/版本不同会进不去');
  }
  if (issues.isEmpty) return null;
  return issues.join('；');
}

/// 本机局域网 IPv4 地址（排除 127.0.0.1 与链路本地 169.254）。
/// 返回 [(接口名, IP)]。
Future<List<(String, String)>> lanAddresses() async {
  final out = <(String, String)>[];
  try {
    final ifaces = await NetworkInterface.list(
      includeLoopback: false,
      type: InternetAddressType.IPv4,
    );
    for (final iface in ifaces) {
      for (final addr in iface.addresses) {
        final ip = addr.address;
        if (ip == '127.0.0.1' || ip.startsWith('169.254.')) continue;
        out.add((iface.name, ip));
      }
    }
  } catch (_) {}
  return out;
}

/// 联机配置指纹：让双方对比 MC 版本、加载器、已启用模组是否一致。
/// 只取「启用」的模组文件名做哈希，忽略禁用项与汉化备份。
///
/// 关键取舍：**不把文件大小/哈希算进指纹**。本工具的汉化会重写 jar 内的
/// lang 资源，文件大小随之改变；若按大小算，同一套模组的「汉化版」与
/// 「原版」指纹必然不同，双方会被误导以为不能联机。服务端（Forge/NeoForge）
/// 只校验 modId + 版本，不校验 jar 字节，所以按文件名判断才是对的。
class MpFingerprint {
  final String mcVersion;
  final String loader;
  final int modCount;
  final String hash; // 12 位十六进制短哈希
  final List<String> modNames;
  /// 生成指纹的启动器名与版本，方便对方一眼看出「你用的是哪个客户端」。
  final String launcherName;
  final String launcherVersion;

  const MpFingerprint({
    required this.mcVersion,
    required this.loader,
    required this.modCount,
    required this.hash,
    required this.modNames,
    this.launcherName = '',
    this.launcherVersion = '',
  });

  /// 生成可发给好友比对的文本。
  String get shareText {
    final who = launcherName.isEmpty
        ? ''
        : '${launcherVersion.isEmpty ? launcherName : '$launcherName v$launcherVersion'} · ';
    return '联机配置：MC $mcVersion · $loader · $modCount 个模组\n'
        '${who}指纹 $hash';
  }

  @override
  String toString() => shareText;
}

/// 从实例与模组目录生成指纹。
MpFingerprint buildFingerprint(
  InstanceInfo? inst,
  String modsDir, {
  String launcherName = '',
  String launcherVersion = '',
}) {
  final mcVersion = inst?.mcVersion ?? '未知';
  final loader = inst?.loader ?? '未知';
  final mods = listMods(modsDir, readMeta: false)
      .where((m) => m.enabled)
      .toList()
    ..sort((a, b) => a.fileName.toLowerCase().compareTo(b.fileName.toLowerCase()));
  final names = mods.map((m) => m.fileName).toList();
  // 指纹格式 v2：只含版本/加载器/文件名。前缀固定，便于日后演进时区分。
  final payload = utf8.encode(
    'v2|$mcVersion|$loader|\n${names.join('\n')}',
  );
  final digest = md5.convert(payload).toString();
  return MpFingerprint(
    mcVersion: mcVersion,
    loader: loader,
    modCount: mods.length,
    hash: digest.substring(0, 12),
    modNames: names,
    launcherName: launcherName,
    launcherVersion: launcherVersion,
  );
}

/// 导出可粘贴给好友的模组清单（一行一个文件名）。
String buildModListText(MpFingerprint fp) {
  final b = StringBuffer()
    ..writeln('MC ${fp.mcVersion} | ${fp.loader} | ${fp.modCount} 个模组');
  for (final n in fp.modNames) {
    b.writeln('- $n');
  }
  return b.toString();
}

/// 两边模组清单的差异。
class ModListDiff {
  /// 本地有、对方没有（对方进服会被踢 / 自己看不到对方的方块）。
  final List<String> onlyLocal;
  /// 对方有、本地没有。
  final List<String> onlyRemote;
  final int common;
  const ModListDiff({
    required this.onlyLocal,
    required this.onlyRemote,
    required this.common,
  });

  bool get same => onlyLocal.isEmpty && onlyRemote.isEmpty;
}

/// 解析一份模组清单文本。兼容三种来源：
/// 本工具导出的 `- xxx.jar` 列表、服务器/整合包附带的 mods.txt、
/// 以及直接从文件夹复制的一串文件名。只认含 `.jar` 的行。
List<String> parseModList(String text) {
  final out = <String>[];
  for (final raw in text.split(RegExp(r'\r\n|\r|\n'))) {
    var line = raw.trim();
    if (line.isEmpty) continue;
    // 去掉常见的列表前缀与序号。
    line = line.replaceFirst(RegExp(r'^[-*•]\s*'), '');
    line = line.replaceFirst(RegExp(r'^\d+[.)、]\s*'), '');
    final lower = line.toLowerCase();
    if (!lower.endsWith('.jar') && !lower.contains('.jar.disabled')) continue;
    final name = line.split(RegExp(r'[\\/]')).last.trim();
    if (name.isEmpty) continue;
    if (!out.contains(name)) out.add(name);
  }
  return out;
}

/// 比对本地与对方清单。文件名比较不区分大小写（Windows 语义）。
/// 汉化不改文件名，所以「汉化版 vs 原版」会正确判为一致。
ModListDiff diffModLists(String localText, String remoteText) {
  final local = parseModList(localText);
  final remote = parseModList(remoteText);
  final remoteSet = remote.map((e) => e.toLowerCase()).toSet();
  final localSet = local.map((e) => e.toLowerCase()).toSet();
  final onlyLocal = local
      .where((e) => !remoteSet.contains(e.toLowerCase()))
      .toList()
    ..sort();
  final onlyRemote = remote
      .where((e) => !localSet.contains(e.toLowerCase()))
      .toList()
    ..sort();
  final common = local.where((e) => remoteSet.contains(e.toLowerCase())).length;
  return ModListDiff(
    onlyLocal: onlyLocal,
    onlyRemote: onlyRemote,
    common: common,
  );
}

/// 对比两段指纹文本里的哈希，返回是否一致。
/// 接受整段 shareText 或纯哈希，增加容错。
bool fingerprintMatches(String a, String b) {
  final ha = _extractHash(a);
  final hb = _extractHash(b);
  if (ha.isEmpty || hb.isEmpty) return false;
  return ha.toLowerCase() == hb.toLowerCase();
}

String _extractHash(String s) {
  final m = RegExp(r'\b([0-9a-fA-F]{12})\b').firstMatch(s);
  return m?.group(1) ?? '';
}

/// 内网穿透工具条目。
class TunnelTool {
  final String name;
  final String desc;
  final String url;
  final IconHint icon;

  const TunnelTool({
    required this.name,
    required this.desc,
    required this.url,
    required this.icon,
  });
}

/// UI 层用来选图标的轻量枚举，避免核心逻辑依赖 Flutter。
enum IconHint { shield, router, cloud, link }

const List<TunnelTool> kTunnelTools = [
  TunnelTool(
    name: 'ZeroTier',
    desc: '组虚拟局域网，双方加入同一个 Network ID 即可像在同一路由器下联机。免费、最常用。',
    url: 'https://www.zerotier.com/',
    icon: IconHint.shield,
  ),
  TunnelTool(
    name: 'Radmin VPN',
    desc: '一键建/加虚拟网络，无需注册，适合朋友间快速局域网联机。免费。',
    url: 'https://www.radmin-vpn.com/',
    icon: IconHint.router,
  ),
  TunnelTool(
    name: '樱花FRP (SakuraFrp)',
    desc: '国内老牌内网穿透，把本机 25565 映射成公网地址，适合开服给多人。有免费额度。',
    url: 'https://www.natfrp.com/',
    icon: IconHint.cloud,
  ),
  TunnelTool(
    name: 'cpolar / natapp',
    desc: '同样做 TCP 内网穿透，把本地端口暴露到公网；按流量/套餐计费，按需选择。',
    url: 'https://www.cpolar.com/',
    icon: IconHint.link,
  ),
];
