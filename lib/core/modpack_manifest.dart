// 清单定位、MCBBS/Modrinth 元信息与安全路径
// part of 同一 library：共享 modpack.dart 的 import 与私有符号，行为不变。
part of 'modpack.dart';

/// 一次清单命中的结果：类型、zip 内真实条目名、所在目录前缀（'' 或 'MyPack/'）。
class PackManifestHit {
  const PackManifestHit(this.kind, this.entryName, this.prefix);

  final ModpackKind kind;

  /// 条目在 zip 里的原始名字，供 [_zipReadJson] 等按名取用。
  final String entryName;

  /// 清单所在目录（带结尾 /）；根目录时为空串。内容文件（overrides 等）
  /// 通常与清单同级，复制时要带上这个前缀。
  final String prefix;

  @override
  String toString() => '$kind@$entryName';
}

/// 统一的清单定位：识别层（detectModpack）、安装需求层（readPackRequirement）
/// 与安装执行层（installModpack）共用这一张表，避免三处各写一套顺序。
///
/// 优先级按 [kPackManifests]；同一类型先看根目录、再看一级目录，子目录扫描
/// 排除 [内容目录]，避免把 overrides 里的同名 json 当成清单。
PackManifestHit? resolvePackManifest(Iterable<String> entryNames) {
  final root = <String, String>{};
  final nested = <String, ({String raw, String prefix})>{};
  for (final raw in entryNames) {
    final norm = raw.replaceAll(r'\', '/');
    if (norm.isEmpty || norm.endsWith('/')) continue;
    final seg = norm.split('/');
    final low = seg.map((s) => s.toLowerCase()).toList();
    if (low.isEmpty || low.last.isEmpty) continue;
    if (seg.length == 1) {
      root.putIfAbsent(low.last, () => raw);
    } else if (seg.length == 2 && !_kPackContentDirs.contains(low.first)) {
      // 前缀保留原大小写：解压/复制时按它剥路径。
      nested.putIfAbsent(low.last, () => (raw: raw, prefix: '${seg.first}/'));
    }
  }
  for (final e in kPackManifests) {
    final r = root[e.file];
    if (r != null) return PackManifestHit(e.kind, r, '');
    final n = nested[e.file];
    if (n != null) return PackManifestHit(e.kind, n.raw, n.prefix);
  }
  return null;
}

/// 解析 MCBBS `addons[].id`：形如 `238222:4576555`、`curseforge:238222:4576555`。
///
/// 取串里最后两段数字当 (projectID, fileID)：前面可能带平台名前缀，后面可能有
/// 其它数字，倒着取最稳。不是 CurseForge 文件引用（`forge`、`game` 这类
/// 声明加载器/版本的条目）返回 null，由调用方跳过。
(int, int)? parseMcbbsAddonId(Object? raw) {
  final s = '${raw ?? ''}'.trim();
  if (s.isEmpty) return null;
  final nums = RegExp(r'\d+')
      .allMatches(s)
      .map((m) => m.group(0)!)
      .toList(growable: false);
  if (nums.length < 2) return null;
  final pid = int.tryParse(nums[nums.length - 2]);
  final fid = int.tryParse(nums[nums.length - 1]);
  if (pid == null || fid == null || pid <= 0 || fid <= 0) return null;
  return (pid, fid);
}

/// `addons` 里描述游戏本体/加载器的条目（`game`、`forge`、`fabric-loader`…），
/// 不是要下载的 Mod，解析下载清单时必须排除。
bool isMcbbsLoaderOrGameAddon(Object? id) {
  var s = '${id ?? ''}'.toLowerCase().trim();
  if (s.isEmpty) return true;
  // 先剥掉平台前缀：`curseforge:123:456` 里的 "curseforge" 也包含 "forge"，
  // 直接用 contains 会把带平台前缀的 Mod 引用全部误判成加载器条目。
  while (true) {
    final i = s.indexOf(':');
    if (i <= 0) break;
    final head = s.substring(0, i);
    if (head == 'curseforge' || head == 'cf' || head == 'modrinth' || head == 'mr') {
      s = s.substring(i + 1);
    } else {
      break;
    }
  }
  // 纯 `projectID:fileID`（或 `projectID:fileID:...`）是 CurseForge 文件引用。
  if (RegExp(r'^\d+(?::\d+)+$').hasMatch(s)) return false;
  const exact = {
    'game',
    'minecraft',
    'net.minecraft',
    'java',
    'forge',
    'neoforge',
    'fabric',
    'quilt',
    'fabric-loader',
    'quilt-loader',
    'optifine',
    'liteloader',
  };
  if (exact.contains(s) || exact.contains(s.split(':').first)) return true;
  // 兼容 `forge-47.3.12`、`fabric-loader-0.16` 这类带版本后缀的写法；
  // 按首段整词判断，不做宽泛子串匹配。
  final head = s.split(RegExp(r'[-_@\s]')).first;
  return const {
    'forge',
    'neoforge',
    'fabric',
    'quilt',
    'optifine',
    'liteloader',
  }.contains(head);
}

/// 从 MCBBS 清单里取 Minecraft 版本。
///
/// 两代结构都要认：
/// - manifestVersion 1（旧）：`manifest.mcVersion` / `minecraftVersion` /
///   `gameVersion`，或顶层同名键；
/// - manifestVersion 2（新，mcbbs.packmeta 常见）：版本写在 `addons` 数组里，
///   形如 `{"id":"game","version":"1.20.1"}`。旧代码只读顶层字段，新版包就会
///   解析出空版本，安装时误报「整合包未声明 Minecraft 版本」。
String mcbbsMcVersion(Map json) {
  for (final container in [json['manifest'], json]) {
    if (container is! Map) continue;
    for (final k in ['mcVersion', 'minecraftVersion', 'gameVersion']) {
      final v = container[k];
      if (v != null && v is! Map && '$v'.trim().isNotEmpty) return '$v'.trim();
    }
    // 兼容 `minecraft: "1.20.1"` 这种直接写成字符串的旧包
    final mc = container['minecraft'];
    if (mc is String && mc.trim().isNotEmpty) return mc.trim();
  }
  // 新版 addons：id 为 game / minecraft 的条目携带版本号
  final addons = json['addons'];
  if (addons is List) {
    for (final e in addons) {
      if (e is! Map) continue;
      final id = '${e['id'] ?? ''}'.toLowerCase().trim();
      final v = '${e['version'] ?? ''}'.trim();
      if (v.isEmpty) continue;
      if (id == 'game' || id == 'minecraft' || id.contains('minecraft')) {
        return v;
      }
    }
  }
  return '';
}

/// 从 MCBBS 清单里取加载器（forge / neoforge / fabric / quilt）与版本号。
///
/// 新版 `addons` 形如 `{"id":"forge","version":"47.3.12"}`；
/// 旧版写在 `launchInfo.loader` / `manifest.loader` 文本里。
/// 返回归一化后的 (loader, loaderVersion)，识别不出时返回 ('', '')。
(String, String) mcbbsLoader(Map json) {
  final addons = json['addons'];
  if (addons is List) {
    for (final e in addons) {
      if (e is! Map) continue;
      final id = '${e['id'] ?? ''}'.toLowerCase().trim();
      final v = '${e['version'] ?? ''}'.trim();
      if (v.isEmpty) continue;
      final loader = _mcbbsLoaderKey(id);
      if (loader.isNotEmpty) return (loader, v);
    }
  }
  return ('', '');
}

String _mcbbsLoaderKey(String id) {
  if (id.contains('neoforge')) return 'neoforge';
  if (id.contains('forge')) return 'forge';
  if (id.contains('fabric')) return 'fabric';
  if (id.contains('quilt')) return 'quilt';
  return '';
}

/// Modrinth files[] 条目的客户端环境标记：required / optional / unsupported。
/// PCL 同款语义：unsupported 静默跳过、optional 不默认安装、其余视为 required。
/// 兼容直接写成字符串的 `env: 'optional'` 与标准 `env: {client: 'optional'}`。
String mrpackEnvClient(Object? fileEntry) {
  if (fileEntry is! Map) return 'required';
  final env = fileEntry['env'];
  if (env is String) {
    final s = env.toLowerCase().trim();
    if (s == 'optional' || s == 'unsupported') return s;
    return 'required';
  }
  if (env is Map) {
    final v = env['client'];
    if (v is String) {
      final s = v.toLowerCase().trim();
      if (s == 'optional' || s == 'unsupported') return s;
    }
  }
  return 'required';
}

/// overrides 目录（解包时提升到根）
const List<String> overridesDirs = [
  'overrides',
  'client-overrides',
  'server-overrides',
];

/// 扫描/解包时跳过的目录
const Set<String> skipDirs = {
  '_original_mods',
  'modpack_backup',
  '.git',
  '.cache',
  '__pycache__',
  'node_modules',
  'logs',
  'crash-reports',
};

/// Windows 保留设备名（不得作为文件名，否则会被重定向到设备）
const Set<String> _winReservedNames = {
  'CON', 'PRN', 'AUX', 'NUL',
  'COM1', 'COM2', 'COM3', 'COM4', 'COM5', 'COM6', 'COM7', 'COM8', 'COM9',
  'LPT1', 'LPT2', 'LPT3', 'LPT4', 'LPT5', 'LPT6', 'LPT7', 'LPT8', 'LPT9',
};

/// 把 zip 内相对路径安全映射到 root 下（防 zip-slip）
///
/// 早先版本只拒绝字面 `..` 段，属于黑名单思路：无法覆盖 Windows 上
/// 尾随点/空格、保留设备名、NTFS 数据流冒号、盘符段等路径花样，
/// 也没有在规范化后复核包含性。这里改为「逐段白名单过滤 + 落点包含性复核」。
String? safeModpackTarget(String root, String name) {
  if (name.contains('\u0000')) return null;

  final norm = name.replaceAll('\\', '/');
  final parts = norm.split('/');
  final rel = <String>[];
  for (final p in parts) {
    if (p.isEmpty || p == '.') continue; // 前导/重复斜杠、当前目录
    if (p == '..') return null; // 显式拒绝向上跳
    // Windows 会悄悄剥掉尾随的点与空格，`..` 变体可借此逃逸
    if (p != p.trimRight()) return null;
    // NTFS 备用数据流 / 盘符限定段（C:、a:b）
    if (p.contains(':')) return null;
    // 保留设备名（允许扩展名，如 CON.txt 同样是设备）
    final base = p.split('.').first.toUpperCase();
    if (_winReservedNames.contains(base)) return null;
    rel.add(p);
  }
  if (rel.isEmpty) return null;

  final target = [root, ...rel].join(Platform.pathSeparator);

  // 关键一步：规范化后复核目标确实在 root 之内。
  String canon(String s) {
    var x = s.replaceAll('\\', '/');
    while (x.length > 1 && x.endsWith('/')) {
      x = x.substring(0, x.length - 1);
    }
    return Platform.isWindows ? x.toLowerCase() : x;
  }

  final rootCanon = canon(File(root).absolute.path);
  final targetCanon = canon(File(target).absolute.path);
  if (targetCanon != rootCanon && !targetCanon.startsWith('$rootCanon/')) {
    return null;
  }
  return target;
}
