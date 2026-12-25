/// 整合包（modpack）处理：识别 / 解包 / 扫描 / 缺失检测 / 重打包。
///
/// 移植自 Python 版 mc_localizer_core.py 的 detect_modpack /
/// unpack_modpack / scan_modpack_mods / modpack_missing_mods /
/// update_mrpack_index / pack_modpack。
library;

import 'dart:convert';
import 'dart:io';
import 'dart:isolate';


import 'package:archive/archive_io.dart';
import 'package:crypto/crypto.dart';

import 'fs_probe.dart';
import 'game_instance_pack.dart'
    show kFullPackExcludedDirs, isExcludedFullPackFile;
import 'jar_utils.dart' show isDisabledModFileName;

import 'retry_unpack.dart' show retryUnpack;

/// 容错解码 zip/jar 中央目录。
///
/// 不少中文整合包（如「沉浸战斗」）用 GBK 编码文件名且未设置 UTF-8 标志，
/// archive 旧版会直接对文件名做严格 UTF-8 解码并抛 FormatException，
/// 导致整包识别/解包失败、扫描不到任何 Mod。这里给 ZipDecoder 传
/// latin1 作兜底编码：ASCII 路径逐字节无损，非 UTF-8 的 GBK 字节也不会
/// 抛异常（归档库内部会按 CP437 回退），保证 mods/ 下的 JAR 能被扫到。
Archive decodeZipTolerant(InputFileStream input) =>
    ZipDecoder(filenameEncoding: latin1).decodeStream(input);

/// archive 4.x 的 ZipDecoder 对非 zip 文件过于宽松（读不到 EOCD 时返回空
/// Archive 而不抛异常），会把普通文本误判成"有效 zip / 0 Mods"。解码前先
/// 校验本地文件头 magic `PK\x03\x04` / 空归档 `PK\x05\x06` / 跨盘 `PK\x07\x08`。
bool looksLikeZip(String path) {
  try {
    final f = File(path);
    if (!f.existsSync()) return false;
    final raf = f.openSync();
    try {
      final head = raf.readSync(4);
      return head.length == 4 &&
          head[0] == 0x50 &&
          head[1] == 0x4b &&
          (head[2] == 0x03 || head[2] == 0x05 || head[2] == 0x07) &&
          (head[3] == 0x04 || head[3] == 0x06 || head[3] == 0x08);
    } finally {
      raf.closeSync();
    }
  } catch (_) {
    return false;
  }
}

/// 索引文件名
const String mrpackIndex = 'modrinth.index.json';
const String cfManifest = 'manifest.json';
const String mcbbsPackmeta = 'mcbbs.packmeta';
const String mmcPackJson = 'mmc-pack.json';
const String hmclPackJson = 'modpack.json';

/// 整合包清单文件与类型（按优先级排列，与安装页 readPackRequirement 对齐）。
///
/// 清单可能在 zip 根目录或一级目录下（PCL 同款查法），大小写不敏感。
const List<({String file, ModpackKind kind})> kPackManifests = [
  (file: mrpackIndex, kind: ModpackKind.mrpack),
  // PCL ModModpack.vb 同款顺序：mcbbs / mmc 必须在 manifest.json 之前。
  // MCBBS 包常同时带一个带 addons 字段的 manifest.json，先判 manifest 会
  // 误判成 CurseForge，进而取错 MC 版本与加载器。
  (file: mcbbsPackmeta, kind: ModpackKind.mcbbs),
  (file: mmcPackJson, kind: ModpackKind.mmc),
  (file: cfManifest, kind: ModpackKind.curseforge),
  (file: hmclPackJson, kind: ModpackKind.hmcl),
];

/// manifest.json 带 addons 字段的是 MCBBS 包（PCL 同款判别），不是 CurseForge。
/// 用于只有 manifest.json、没有 mcbbs.packmeta 的场景。
bool manifestIsMcbbs(Map json) =>
    json['addons'] is List && (json['addons'] as List).isNotEmpty;

/// 清单可能出现在这些内容目录里（例如某个 Mod 自带 manifest.json），
/// 它们不代表整合包格式，扫描时要排除。
const Set<String> _kPackContentDirs = {
  'overrides',
  'client-overrides',
  'server-overrides',
  '.minecraft',
  'mods',
  'config',
};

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

/// 整合包类型
enum ModpackKind {
  mrpack,
  curseforge,
  mcbbs,
  mmc,
  hmcl,
  directory,
  zip,
  unknown,
}

/// 整合包识别结果
class ModpackInfo {
  final bool ok;
  final ModpackKind kind;
  final String path;
  final String name;
  final String version;
  final String author;
  final String mcVersion;
  final String loader;
  final int modCount;
  final String summary;
  final Map<String, dynamic>? index;
  final String error;

  /// 未解包的 zip 里所有 `.jar` 条目的相对路径（小写、`/` 分隔）。
  /// 用于「还没解压就判断包内是否已自带某个 Mod」：之前只按解包目录判断，
  /// 未解包时一律当成缺失，导致选完包就显示「缺失 N 个 Mod」并触发补下。
  final List<String> archiveJars;

  /// CurseForge 导出包 modlist.html 里的 fileID → 项目 slug 对照。
  ///
  /// CF 的 manifest.json 只记 projectID / fileID，没有文件名；modlist.html
  /// 是导出包时自动生成的，解析它就能在本地把数字 ID 对回 Mod 名字，
  /// 不必为「这个 Mod 是不是已经在包里」逐个联网查 API。
  final Map<int, String> cfFileSlugs;

  ModpackInfo({
    required this.ok,
    required this.kind,
    required this.path,
    this.name = '',
    this.version = '',
    this.author = '',
    this.mcVersion = '',
    this.loader = '',
    this.modCount = 0,
    this.summary = '',
    this.index,
    this.error = '',
    this.archiveJars = const [],
    this.cfFileSlugs = const {},
  });

  String get kindLabel => switch (kind) {
    ModpackKind.mrpack => 'Modrinth 整合包',
    ModpackKind.curseforge => 'CurseForge 整合包',
    ModpackKind.mcbbs => 'MCBBS 整合包',
    ModpackKind.mmc => 'MultiMC 整合包',
    ModpackKind.hmcl => 'HMCL 整合包',
    ModpackKind.directory => '整合包目录',
    ModpackKind.zip => 'zip 压缩包',
    ModpackKind.unknown => '未知',
  };
}

Map<String, dynamic>? _readJsonFile(String path) {
  try {
    final raw = File(path).readAsStringSync();
    final obj = jsonDecode(raw);
    if (obj is Map<String, dynamic>) return obj;
  } catch (_) {}
  return null;
}

/// 从整合包索引里抽取元信息
Map<String, dynamic> _metaFromIndex(
  Map<String, dynamic>? index,
  ModpackKind kind,
) {
  final out = <String, dynamic>{
    'name': '',
    'version': '',
    'author': '',
    'mc_version': '',
    'loader': '',
    'mod_count': 0,
    'summary': '',
  };
  if (index == null) return out;
  if (kind == ModpackKind.mrpack) {
    out['name'] = index['name'] as String? ?? '';
    out['version'] = index['versionId'] as String? ?? '';
    out['summary'] = index['summary'] as String? ?? '';
    final dep = index['dependencies'];
    if (dep is Map<String, dynamic>) {
      out['mc_version'] = dep['minecraft'] as String? ?? '';
      const pairs = [
        ['forge', 'Forge'],
        ['fabric-loader', 'Fabric'],
        ['neoforge', 'NeoForge'],
        ['quilt-loader', 'Quilt'],
      ];
      for (final p in pairs) {
        final v = dep[p[0]];
        if (v != null && '$v'.isNotEmpty) {
          out['loader'] = '${p[1]} $v';
          break;
        }
      }
    }
    final files = index['files'];
    out['mod_count'] = files is List ? files.length : 0;
  } else if (kind == ModpackKind.curseforge) {
    out['name'] = index['name'] as String? ?? '';
    out['version'] = index['version'] as String? ?? '';
    out['author'] = index['author'] as String? ?? '';
    final mc = index['minecraft'];
    if (mc is Map<String, dynamic>) {
      out['mc_version'] = mc['version'] as String? ?? '';
      final loaders = mc['modLoaders'];
      if (loaders is List && loaders.isNotEmpty) {
        final first = loaders.first;
        if (first is Map) out['loader'] = '${first['id'] ?? ''}';
      }
    }
    final files = index['files'];
    out['mod_count'] = files is List ? files.length : 0;
  } else if (kind == ModpackKind.mcbbs) {
    // MCBBS：manifest 包在 manifest 字段下，也可能直接平铺在根。
    final m = index['manifest'] is Map ? index['manifest'] as Map : index;
    out['name'] = m['name'] as String? ?? '';
    out['version'] = m['version'] as String? ?? '';
    // 兼容 manifestVersion 2 的 addons 结构（新 mcbbs.packmeta 常见）。
    out['mc_version'] = mcbbsMcVersion(index);
    final loader = m['loader'] ?? m['loaderVersion'];
    if (loader != null && '$loader'.isNotEmpty) {
      out['loader'] = '$loader';
    } else {
      final fromAddons = mcbbsLoader(index);
      if (fromAddons.$1.isNotEmpty) {
        out['loader'] = '${fromAddons.$1}-${fromAddons.$2}';
      }
    }
    // Mod 数量以 addons 为准：新版 packmeta 的 files[] 是包内文件（config 等）
    // 校验清单，把它的条数当 Mod 数会显示成 0 或明显偏小的数字。
    final addons = index['addons'];
    if (addons is List && addons.isNotEmpty) {
      final remote = addons
          .whereType<Map>()
          .where((e) => !isMcbbsLoaderOrGameAddon(e['id']))
          .length;
      out['mod_count'] = remote;
    } else {
      final files = m['files'] ?? index['files'];
      out['mod_count'] = files is List ? files.length : 0;
    }
  } else if (kind == ModpackKind.mmc) {
    // MultiMC/mmc-pack.json：components 里含 minecraft 与加载器版本。
    final comps = index['components'];
    if (comps is List) {
      for (final c in comps.whereType<Map>()) {
        final uid = '${c['uid'] ?? ''}'.toLowerCase();
        final v = '${c['version'] ?? ''}';
        if (uid == 'net.minecraft') {
          out['mc_version'] = v;
        } else if (uid.contains('neoforge') ||
            uid.contains('forge') ||
            uid.contains('fabric') ||
            uid.contains('quilt')) {
          final key = uid.contains('neoforge')
              ? 'NeoForge'
              : uid.contains('forge')
                  ? 'Forge'
                  : uid.contains('fabric')
                      ? 'Fabric'
                      : 'Quilt';
          out['loader'] = '$key $v';
        }
      }
    }
  } else if (kind == ModpackKind.hmcl) {
    // HMCL/modpack.json：name + version.id（内嵌 MC 版本号）。
    out['name'] = index['name'] as String? ?? '';
    final mc = index['minecraft'] ?? index['mcVersion'] ?? index['gameVersion'];
    out['mc_version'] = mc is String ? mc : '';
    final ver = index['version'];
    if (ver is Map) {
      final id = '${ver['id'] ?? ''}';
      if (out['mc_version'] == '') {
        final vm = RegExp(r'\d+\.\d+(?:\.\d+)?').firstMatch(id);
        if (vm != null) out['mc_version'] = vm.group(0)!;
      }
      out['loader'] = id;
    }
    final files = index['files'];
    out['mod_count'] = files is List ? files.length : 0;
  }
  return out;
}

/// 识别本地整合包类型与基本信息。
ModpackInfo detectModpack(String path) {
  final basename = path
      .replaceAll(RegExp(r'[\\/]+$'), '')
      .split(RegExp(r'[\\/]'))
      .last;
  if (!File(path).existsSync() && !Directory(path).existsSync()) {
    return ModpackInfo(
      ok: false,
      kind: ModpackKind.unknown,
      path: path,
      name: basename,
      error: '路径不存在',
    );
  }

  Map<String, dynamic>? index;
  var kind = ModpackKind.unknown;

  if (Directory(path).existsSync()) {
    kind = ModpackKind.directory;
    // 目录同样按清单表逐个找，兼容根目录与一层子目录。
    for (final entry in kPackManifests) {
      final manifest = File('$path${Platform.pathSeparator}${entry.file}');
      if (!manifest.existsSync()) continue;
      index = _readJsonFile(manifest.path);
      kind = entry.kind;
      if (kind == ModpackKind.curseforge &&
          index != null &&
          manifestIsMcbbs(index)) {
        kind = ModpackKind.mcbbs;
      }
      break;
    }
    final meta = _metaFromIndex(index, kind);
    return ModpackInfo(
      ok: true,
      kind: kind,
      path: path,
      name: meta['name'] as String? ?? basename,
      version: meta['version'] as String? ?? '',
      author: meta['author'] as String? ?? '',
      mcVersion: meta['mc_version'] as String? ?? '',
      loader: meta['loader'] as String? ?? '',
      modCount: meta['mod_count'] as int? ?? 0,
      summary: meta['summary'] as String? ?? '',
      index: index,
    );
  }

  if (!File(path).existsSync()) {
    return ModpackInfo(
      ok: false,
      kind: ModpackKind.unknown,
      path: path,
      name: basename,
      error: '路径不存在',
    );
  }

  // 文件：判断是否 zip。
  // archive 4.x 对非 zip 文件返回空 Archive 而不抛异常，先校验 magic 防止
  // 把 readme.txt 之类的普通文件误判成「有效 zip / 0 Mods」。
  if (!looksLikeZip(path)) {
    return ModpackInfo(
      ok: false,
      kind: ModpackKind.unknown,
      path: path,
      name: basename,
      error: '不是有效的 zip 压缩包（.mrpack / .zip）',
    );
  }
  // 用 InputFileStream 流式解码而非 readAsBytesSync + decodeBytes：后者会把
  // 整包读进内存再复制一份解码，几百 MB 的整合包极易 OOM / 卡死，是用户
  // 反馈「zip 解析不了」的主因。流式解码只读中央目录，内存占用与包大小无关。
  Archive archive;
  try {
    final input = InputFileStream(path);
    try {
      archive = decodeZipTolerant(input);
    } finally {
      input.close();
    }
  } catch (_) {
    return ModpackInfo(
      ok: false,
      kind: ModpackKind.unknown,
      path: path,
      name: basename,
      error: '不是有效的 zip 压缩包（.mrpack / .zip）',
    );
  }
  final names = archive.files.map((f) => f.name).toList();

  kind = ModpackKind.zip;
  // 清单可能在 zip 根目录或一级目录下（PCL 同款查法），按优先级选一种。
  // 定位统一走 resolvePackManifest，与安装执行层共用同一张表、同一套顺序，
  // 避免「这里认得、那里报未识别」。
  final hit = resolvePackManifest(names);
  if (hit != null) {
    kind = hit.kind;
    index = _zipReadJson(path, hit.entryName);
    // manifest.json 带 addons 的实为 MCBBS 包（PCL 同款），改判类型，
    // 让版本/加载器走 MCBBS 解析而不是 CF 的 minecraft.version。
    if (kind == ModpackKind.curseforge &&
        index != null &&
        manifestIsMcbbs(index)) {
      kind = ModpackKind.mcbbs;
    }
  }

  if (index == null && kind != ModpackKind.zip) {
    return ModpackInfo(
      ok: false,
      kind: kind,
      path: path,
      name: basename,
      error: '整合包索引 ${_manifestNameFor(kind)} 无法解析',
    );
  }
  final meta = kind == ModpackKind.zip
      ? _plainZipMeta(names, basename)
      : _metaFromIndex(index, kind);
  // PCL/HMCL「完整包」：没有清单，版本信息藏在
  // .minecraft/versions/<name>/<name>.json。补一次探测，让「未声明 MC 版本」
  // 不再误报，也让依赖补下能拿到正确版本。
  if (kind == ModpackKind.zip &&
      (meta['mc_version'] as String? ?? '').isEmpty) {
    final full = _readFullPackVersionMeta(archive);
    if (full != null) {
      meta['mc_version'] = full.mcVersion;
      if ((meta['loader'] as String? ?? '').isEmpty) {
        meta['loader'] = full.loader;
      }
    }
  }
  // CurseForge 导出包自带 modlist.html（fileID → 项目 slug）：解析一次就能
  // 在「包内是否已自带某 Mod」的判断里对回名字，省掉逐个联网查 API。
  var cfSlugs = const <int, String>{};
  if (kind == ModpackKind.curseforge) {
    final entry = _shortestEntryEndingWith(names, 'modlist.html');
    if (entry != null) {
      final html = _zipReadText(path, entry);
      if (html != null && html.isNotEmpty) {
        cfSlugs = cfSlugsFromModlist(html);
      }
    }
  }
  return ModpackInfo(
    ok: true,
    kind: kind,
    path: path,
    name: meta['name'] as String? ?? basename,
    version: meta['version'] as String? ?? '',
    author: meta['author'] as String? ?? '',
    mcVersion: meta['mc_version'] as String? ?? '',
    loader: meta['loader'] as String? ?? '',
    modCount: meta['mod_count'] as int? ?? 0,
    summary: meta['summary'] as String? ?? '',
    index: index,
    archiveJars: _jarEntriesIn(names),
    cfFileSlugs: cfSlugs,
  );
}

/// 从 CurseForge 整合包的 modlist.html 提取 fileID → 项目 slug。
///
/// 链接形如 `https://www.curseforge.com/minecraft/mc-mods/jei/files/4593542`，
/// 同一 Mod 会有多个条目（不同版本），都收下无妨：fileID 是唯一键。
Map<int, String> cfSlugsFromModlist(String html) {
  final out = <int, String>{};
  final re = RegExp(
    r'/mc-mods/([a-z0-9._-]+)/files/(\d+)',
    caseSensitive: false,
  );
  for (final m in re.allMatches(html)) {
    final slug = m.group(1)!.toLowerCase();
    final fid = int.tryParse(m.group(2)!);
    if (fid != null && slug.isNotEmpty) out[fid] = slug;
  }
  return out;
}

/// zip 里以 [suffix] 结尾的最短路径条目（优先根目录，排除 overrides 里的副本）。
/// 返回原始条目名（保留大小写），以便按名精确读取。
String? _shortestEntryEndingWith(List<String> names, String suffix) {
  String? best;
  var bestLen = 1 << 30;
  for (final n in names) {
    final norm = n.replaceAll('\\', '/').toLowerCase();
    if (!norm.endsWith(suffix)) continue;
    if (norm.length < bestLen) {
      best = n;
      bestLen = norm.length;
    }
  }
  return best;
}

/// zip 中央目录里的 mod jar 条目（小写、`/` 分隔）：判断包内自带 Mod 用。
///
/// 只认位于 `mods/` 目录下的 jar（含 `overrides/mods/`、带一层顶层文件夹
/// 的 `<包名>/mods/`），其它位置（resourcepacks 等）的 jar 不算。
List<String> _jarEntriesIn(List<String> names) {
  final out = <String>[];
  for (final n in names) {
    final norm = n.replaceAll('\\', '/').toLowerCase();
    if (!norm.endsWith('.jar')) continue;
    if (isDisabledModFileName(norm) || norm.endsWith('_zh_cn.jar')) continue;
    if (!norm.startsWith('mods/') && !norm.contains('/mods/')) continue;
    out.add(norm);
  }
  return out;
}

String _manifestNameFor(ModpackKind kind) => switch (kind) {
      ModpackKind.mrpack => mrpackIndex,
      ModpackKind.curseforge => cfManifest,
      ModpackKind.mcbbs => mcbbsPackmeta,
      ModpackKind.mmc => mmcPackJson,
      ModpackKind.hmcl => hmclPackJson,
      _ => '整合包清单',
    };

Map<String, dynamic>? _zipReadJson(String path, String entry) {
  InputFileStream? input;
  try {
    input = InputFileStream(path);
    final archive = decodeZipTolerant(input);
    for (final f in archive.files) {
      if (f.name == entry) {
        final raw = f.content;
        final obj = jsonDecode(utf8.decode(raw, allowMalformed: true));
        if (obj is Map<String, dynamic>) return obj;
      }
    }
  } catch (_) {
  } finally {
    try {
      input?.close();
    } catch (_) {}
  }
  return null;
}

/// 读 zip 内单个文本条目（modlist.html 等）。失败返回 null。
String? _zipReadText(String path, String entry) {
  InputFileStream? input;
  try {
    input = InputFileStream(path);
    final archive = decodeZipTolerant(input);
    for (final f in archive.files) {
      if (f.name != entry) continue;
      return utf8.decode(f.content, allowMalformed: true);
    }
  } catch (_) {
  } finally {
    try {
      input?.close();
    } catch (_) {}
  }
  return null;
}

/// 普通 zip（无 mrpack / manifest 索引）：从包内文件名推断基本信息。
///
/// 这类包通常是玩家自己打包的「直接可玩」整合包，mods 就在 `mods/` 或
/// `overrides/mods/` 下。之前 modCount 恒为 0，UI 显示「0 Mods」，让用户
/// 误以为解析失败；这里数出 jar 数、取顶层目录名作为包名。
Map<String, dynamic> _plainZipMeta(List<String> names, String basename) {
  var jarCount = 0;
  final topDirs = <String>{};
  for (final raw in names) {
    final n = raw.replaceAll('\\', '/');
    final lower = n.toLowerCase();
    if (lower.endsWith('.jar') &&
        (lower.contains('/mods/') || lower.startsWith('mods/'))) {
      jarCount++;
    }
    final first = n.split('/').firstWhere((s) => s.isNotEmpty, orElse: () => '');
    if (first.isNotEmpty &&
        !['mods', 'config', 'overrides', 'resourcepacks', 'options.txt']
            .contains(first.toLowerCase())) {
      topDirs.add(first);
    }
  }
  var stem = basename.replaceFirst(RegExp(r'\.zip$', caseSensitive: false), '');
  if (stem.isEmpty && topDirs.length == 1) stem = topDirs.first;
  return {
    'name': stem,
    'version': '',
    'author': '',
    'mc_version': '',
    'loader': '',
    'mod_count': jarCount,
    'summary': '',
  };
}

/// 从 PCL/HMCL 完整包的版本 json 提取 (MC 版本, 加载器版本串)。
/// 只匹配 `.minecraft/versions/<任意目录>/<*.json>`，避免误读 config 里的 json。
({String mcVersion, String loader})? _readFullPackVersionMeta(Archive archive) {
  for (final f in archive.files) {
    final n = f.name.replaceAll('\\', '/').toLowerCase();
    final parts = n.split('/');
    final i = parts.indexOf('.minecraft');
    if (i < 0 || parts.length < i + 4) continue;
    if (parts[i + 1] != 'versions') continue;
    if (!parts.last.endsWith('.json')) continue;
    try {
      final text = utf8.decode(f.content, allowMalformed: true);
      final meta = parseFullPackVersionText(text);
      if (meta != null) return meta;
    } catch (_) {}
  }
  return null;
}

/// 纯解析：从完整包的版本 json 文本里找 MC 版本与加载器版本。
/// 这类 forge 版本 json 常没有 inheritsFrom，MC 版本藏在 library 路径/版本串里，
/// 用保守正则匹配 `1.20.1` / `1.12.2` 这类版本号；加载器取 `forge-<ver>`、
/// `fmlloader:<mc>-<ver>`、`neoforge:<ver>` 等坐标。
({String mcVersion, String loader})? parseFullPackVersionText(String text) {
  Map<dynamic, dynamic>? json;
  try {
    final decoded = jsonDecode(text);
    if (decoded is Map) json = decoded;
  } catch (_) {}

  const kMcRe = r'1\.(?:5|6|7|8|9|1\d|2[01])(?:\.\d+)?';
  String? pickMc(String s) {
    final t = s.trim();
    if (t.isEmpty) return null;
    final full = RegExp('^$kMcRe\$').firstMatch(t);
    if (full != null) return full.group(0);
    // id 常是 `1.12.2-forge-14.23.5.2859` / `1.21.1-NeoForge_21.1.119`。
    final prefix = RegExp('^($kMcRe)(?=[-_\\s])').firstMatch(t);
    return prefix?.group(1);
  }

  final libs = <String>[];
  if (json != null && json['libraries'] is List) {
    for (final l in (json['libraries'] as List)) {
      if (l is Map && l['name'] is String) libs.add(l['name'] as String);
    }
  }

  String? mc;
  String? loader;

  // 1) 先看依赖坐标：forge/neoforge/fabric 坐标里带 MC 前缀或加载器版本。
  for (final n in libs) {
    final parts = n.split(':');
    if (parts.length < 3) continue;
    final ver = parts[2].split('@').first;
    if (parts[0] == 'net.minecraft' &&
        (parts[1] == 'client' || parts[1] == 'server')) {
      mc ??= pickMc(ver);
    } else if (n.startsWith('net.minecraftforge:forge:')) {
      final i = ver.indexOf('-');
      if (i > 0) {
        mc ??= pickMc(ver.substring(0, i));
        loader ??= 'forge-${ver.substring(i + 1)}';
      }
    } else if (n.startsWith('net.minecraftforge:fmlloader:')) {
      // 1.17+ Forge 不再带 `net.minecraftforge:forge:`，改由 fmlloader 给出
      // `1.20.1-47.4.6`。
      final i = ver.indexOf('-');
      if (i > 0) {
        mc ??= pickMc(ver.substring(0, i));
        loader ??= 'forge-${ver.substring(i + 1)}';
      }
    } else if (n.startsWith('net.neoforged:neoforge:')) {
      loader ??= 'neoforge-$ver';
    } else if (n.startsWith('net.fabricmc:fabric-loader:')) {
      loader ??= 'fabric-$ver';
    } else if (n.startsWith('org.quiltmc:quilt-loader:')) {
      loader ??= 'quilt-$ver';
    } else if (n.startsWith('com.cleanroommc:cleanroom:')) {
      loader ??= 'cleanroom-$ver';
    } else if (n.startsWith('net.fabricmc:intermediary:') ||
        n.startsWith('net.fabricmc:yarn:')) {
      mc ??= pickMc(ver.split('+').first);
    }
  }

  // 2) 版本 json 顶层字段：clientVersion / inheritsFrom / jar / id。
  if (json != null) {
    for (final key in const ['clientVersion', 'inheritsFrom', 'jar']) {
      final v = json[key];
      if (v is String) mc ??= pickMc(v);
    }
    final id = '${json['id'] ?? ''}';
    mc ??= pickMc(id);
    loader ??= _loaderFromText(id);
  }

  // 3) 文本兜底：统计出现次数，优先出现最多/带三段号的 MC 版本，
  // 避免把 `net.minecraft:launchwrapper:1.12` 这类库版本当成 MC 版本。
  if (mc == null) {
    final three = RegExp(r'\b1\.(?:5|6|7|8|9|1\d|2[01])\.\d+\b')
        .allMatches(text)
        .map((m) => m.group(0)!)
        .toList();
    final matches = three.isNotEmpty
        ? three
        : RegExp(r'\b1\.(?:7|8|9|1\d|2[01])\b')
            .allMatches(text)
            .map((m) => m.group(0)!)
            .toList();
    if (matches.isNotEmpty) {
      final counts = <String, int>{};
      for (final s in matches) {
        counts[s] = (counts[s] ?? 0) + 1;
      }
      var best = matches.first;
      var bestCount = counts[best]!;
      for (final s in counts.keys) {
        if (counts[s]! > bestCount) {
          best = s;
          bestCount = counts[s]!;
        }
      }
      mc = best;
    }
  }
  if (mc == null) return null;

  loader ??= _loaderFromText(text);
  // 老 Forge 版本号常单独出现为 47.x.x（1.20.1 对应 forge 47），兜底识别。
  if (loader == null) {
    final num = RegExp(r'\b(?:4[0-9])\.\d+\.\d+\b').firstMatch(text)?.group(0);
    if (num != null) loader = 'forge-$num';
  }
  return (mcVersion: mc, loader: loader ?? '');
}

/// 从加载器 id/文本里抠出「加载器-版本」串，覆盖 NeoForge/Forge 老新版、
/// Fabric/Quilt/Cleanroom。识别不到返回 null。
String? _loaderFromText(String text) {
  final lower = text.toLowerCase();
  // NeoForge 必须先于 Forge 判断，否则 `neoforge-21.1.119` 会被切成
  // `forge-21.1.119`，导致加载器类型误判成 Forge。
  final neo = RegExp(r'neoforge[-_: ]?([0-9][0-9.]*)').firstMatch(lower);
  if (neo != null) return 'neoforge-${_trimDot(neo.group(1)!)}';
  final clean = RegExp(r'cleanroom[-_: ]?([0-9][0-9.]*)').firstMatch(lower);
  if (clean != null) return 'cleanroom-${_trimDot(clean.group(1)!)}';
  final fab = RegExp(r'(?:fabric[-_ ]loader|fabric)[-_: ]([0-9][0-9.]*)')
      .firstMatch(lower);
  if (fab != null) return 'fabric-${_trimDot(fab.group(1)!)}';
  final quilt = RegExp(r'quilt[-_ ]loader[-_: ]([0-9][0-9.]*)').firstMatch(lower);
  if (quilt != null) return 'quilt-${_trimDot(quilt.group(1)!)}';

  var from = 0;
  while (true) {
    final i = lower.indexOf('forge', from);
    if (i < 0) break;
    from = i + 5;
    if (i >= 3 && lower.substring(i - 3, i) == 'neo') continue;
    var j = i + 5;
    if (j < lower.length &&
        (lower[j] == '-' || lower[j] == '_' || lower[j] == ':')) {
      j++;
    }
    final m = RegExp(r'^(\d[\d.]*)(?:-(\d[\d.]*))?')
        .firstMatch(lower.substring(j));
    if (m == null) continue;
    final second = m.group(2);
    if (second != null && second.isNotEmpty) {
      return 'forge-${_trimDot(second)}';
    }
    final first = _trimDot(m.group(1)!);
    if (first.isNotEmpty) return 'forge-$first';
  }
  return null;
}

String _trimDot(String s) => s.endsWith('.') ? s.substring(0, s.length - 1) : s;

/// 解包统计
class UnpackStats {
  int files = 0;
  int overrides = 0;
  int errors = 0;
}

/// 把整合包展开成一个「可直接游玩的目录」。
/// 返回 (ok, msg, stats)。
(ModpackInfoUnpack?, String, UnpackStats) unpackModpack(
  String path,
  String outDir, {
  void Function(int done, int total, String phase)? progressCb,
}) {
  final stats = UnpackStats();
  if (!File(path).existsSync() && !Directory(path).existsSync()) {
    return (null, '路径不存在', stats);
  }
  Directory(outDir).createSync(recursive: true);

  // 目录：整体复制（跳过 SKIP_DIRS）
  if (Directory(path).existsSync()) {
    final ok = _copyDir(path, outDir, stats);
    final msg =
        '已复制目录：${stats.files} 个文件'
        '${stats.errors > 0 ? '（${stats.errors} 个文件复制失败，详见日志）' : ''}';
    return (
      ModpackInfoUnpack(ok: ok, files: stats.files, overrides: stats.overrides),
      msg,
      stats,
    );
  }

  // zip / mrpack：流式解压。整包 readAsBytesSync + decodeBytes 会把大整合包
  // 整体载入内存并再复制一份，几百 MB 时极易失败；InputFileStream 按需读取。
  InputFileStream? input;
  try {
    input = InputFileStream(path);
    final archive = decodeZipTolerant(input);
    final total = archive.files.length;
    var i = 0;
    for (final item in archive.files) {
      if (item.isFile) {
        final target = safeModpackTarget(outDir, item.name);
        if (target != null) {
          try {
            final data = item.content;
            File(target).parent.createSync(recursive: true);
            File(target).writeAsBytesSync(data);
            stats.files++;
          } catch (_) {
            stats.errors++;
          }
        }
      }
      i++;
      if (i % 20 == 0) progressCb?.call(i, total, '解包');
    }
  } catch (e) {
    return (null, '解压失败：$e', stats);
  } finally {
    try {
      input?.close();
    } catch (_) {}
  }

  // overrides 提升到根
  for (final od in overridesDirs) {
    final src = '$outDir${Platform.pathSeparator}$od';
    if (!Directory(src).existsSync()) continue;
    _copyDir(src, outDir, stats, isOverride: true);
    try {
      Directory(src).deleteSync(recursive: true);
    } catch (_) {}
  }

  final msg =
      '已解包：${stats.files} 个文件'
      '${stats.overrides > 0 ? '，overrides 提升 ${stats.overrides} 个' : ''}'
      '${stats.errors > 0 ? '（${stats.errors} 个文件复制失败，详见日志）' : ''}';
  return (
    ModpackInfoUnpack(ok: true, files: stats.files, overrides: stats.overrides),
    msg,
    stats,
  );
}

/// 在后台 isolate 里解包，避免 1~2 GB 完整包的同步解压卡死 UI（白屏）。
/// 闭包必须放在顶层函数里，否则 Isolate.run 序列化时会捕获调用方的 this。
/// 进度回传在 isolate 场景下不便实现，调用方改用阶段式提示；解包完成后
/// 一次性刷新进度即可。
Future<(ModpackInfoUnpack?, String, UnpackStats)> unpackModpackInIsolate(
  String path,
  String outDir,
) => Isolate.run(() => unpackModpack(path, outDir));

/// 带 PCL 同款 5 次重试的解包（在 isolate 内执行，主线程不卡）。
/// 文件被占用 / 临时 IO 失败时按 2s×次数 递增等待后重试；
/// [onRetry] 供 UI 显示「第 N 次重试」。
Future<(ModpackInfoUnpack?, String, UnpackStats)> unpackModpackWithRetry(
  String path,
  String outDir, {
  void Function(int attempt, Object? error)? onRetry,
}) =>
    retryUnpack<(ModpackInfoUnpack?, String, UnpackStats)>(
      action: (a) => unpackModpackInIsolate(path, outDir),
      succeeded: (r) => !r.$2.startsWith('解压失败') && r.$2.isNotEmpty,
      onRetry: onRetry,
    );

/// 「放入即一键汉化」流水线使用的自动解包目录。
///
/// 固定放在数据目录下的 `modpack_work/<包名>`，不弹目录选择框。同名目录
/// 复用（上次汉化的产物还在），换包时按包名区分互不覆盖。
String modpackWorkDir(String dataDir, String packName) {
  var safe = packName.trim();
  if (safe.isEmpty) safe = 'modpack';
  // 只保留文件系统安全字符，避免包名里的 / \ : * 等造成乱目录。
  safe = safe.replaceAll(RegExp(r'[<>:"/\\|?*\x00-\x1f]'), '_');
  if (safe.length > 80) safe = safe.substring(0, 80);
  return '$dataDir${Platform.pathSeparator}modpack_work'
      '${Platform.pathSeparator}$safe';
}

/// 目录里是否已经有解包内容（用于判定「仅补下」能否复用旧工作目录）。
///
/// 只探测几个标志性路径，不遍历整棵树：几百 MB 的包全量 listSync 本身
/// 就是一次多余的全盘扫描。命中任一即认为解包过。
bool isUnpackedWorkDir(String dir) {
  if (!Directory(dir).existsSync()) return false;
  const probes = <String>[
    'mods',
    'config',
    'manifest.json',
    'modrinth.index.json',
    'minecraftinstance.json',
  ];
  final sep = Platform.pathSeparator;
  for (final name in probes) {
    final path = '$dir$sep$name';
    if (File(path).existsSync() || Directory(path).existsSync()) return true;
  }
  return false;
}

/// 「仅补下」是否可以复用已有工作目录，从而跳过「删目录 + 重新解包」。
///
/// 补下是增量语义：复用后只下缺失的依赖与 Mod。完整一键汉化（fetchOnly=false）
/// 必须清空重解包，避免上一轮汉化产物 / 中间文件混进新包。
bool canReuseWorkDirForFetch({required bool fetchOnly, String? unpackDir}) =>
    fetchOnly && unpackDir != null && isUnpackedWorkDir(unpackDir);

/// 汉化后整合包的默认输出路径（与原始包同目录，名字加 `_汉化`）。
///
/// 用户不必再手选保存位置；重打包产物直接可用于「安装整合包」。
/// 保持原格式：mrpack 仍出 mrpack，普通 zip / CurseForge / 目录都出 zip。
String modpackLocalizedOutputPath(String packPath, ModpackKind kind) {
  final ext = kind == ModpackKind.mrpack ? 'mrpack' : 'zip';
  final dir = File(packPath).parent.path;
  var stem = packPath
      .split(RegExp(r'[\\/]'))
      .last
      .replaceFirst(RegExp(r'\.(mrpack|zip)$', caseSensitive: false), '');
  if (stem.isEmpty) stem = 'modpack';
  return '$dir${Platform.pathSeparator}${stem}_汉化.$ext';
}

/// 「按配置补充成完整包」的默认输出路径：与原包同目录，名字加 `_完整包`。
///
/// 统一出 `.zip`（不是 mrpack）：完整包含全部实际文件（mods / config /
/// assets 等），导入任何启动器都不需要再联网下载。
String modpackCompletePackPath(String packPath) {
  final dir = File(packPath).parent.path;
  var stem = packPath
      .split(RegExp(r'[\\/]'))
      .last
      .replaceFirst(RegExp(r'\.(mrpack|zip)$', caseSensitive: false), '');
  if (stem.isEmpty) stem = 'modpack';
  return '$dir${Platform.pathSeparator}${stem}_完整包.zip';
}

/// 完整包落盘路径：优先源包同目录；只读卷 / 网盘挂载点不可写时退回数据目录。
///
/// [fallbackDir] 传数据目录（`cfg.dataDir`），回退到 `modpack_work/<文件名>`。
String modpackCompletePackOutputPath(
  String packPath, {
  String? fallbackDir,
}) {
  final primary = modpackCompletePackPath(packPath);
  if (isWritableDir(File(primary).parent.path)) return primary;
  final fb = (fallbackDir ?? '').trim();
  if (fb.isEmpty) return primary;
  final name = primary.split(RegExp(r'[\\/]')).last;
  return '$fb${Platform.pathSeparator}modpack_work'
      '${Platform.pathSeparator}$name';
}

/// 已有完整包是否仍然对得上工作目录内容（据此避免每次重打 GB 级包）。
///
/// 判据：工作目录里没有比完整包更新的文件。补下过新 Mod、改过 config 都会
/// 让某个文件变新，此时返回 false 要求重打；完整包缺失或为空也返回 false。
bool isCompletePackUpToDate(String completePath, String workDir) {
  final f = File(completePath);
  if (!f.existsSync()) return false;
  try {
    if (f.lengthSync() == 0) return false;
  } catch (_) {
    return false;
  }
  final packedAt = f.lastModifiedSync();
  try {
    for (final ent in Directory(workDir).listSync(recursive: true)) {
      if (ent is File && ent.lastModifiedSync().isAfter(packedAt)) return false;
    }
  } catch (_) {
    return false;
  }
  return true;
}

/// 汉化失败「留存完整包」时该写到哪个路径；返回 null 表示就用默认路径。
///
/// 为什么不能直接看当前 `_completePackPath`：连续失败两次时，第一次已经把
/// 它改成了 `<默认>_补下留存.zip`，第二次若按「当前不是留存包才另存」判断，
/// 就会退回默认路径**覆盖掉用户手动生成的那份**，随后汉化成功又被
/// 「成功只留汉化包」删掉。所以判据必须落在默认路径上，而不是当前路径。
///
/// - 默认路径不存在 → 直接写默认路径（这份本身就是我们留的）。
/// - 默认路径存在且已标记为留存产物（`currentIsRetention` 且路径相同）
///   → 仍是我们的文件，覆盖它。
/// - 其余情况 → 默认路径归用户，另存 `_补下留存.zip`，绝不覆盖。
String? completePackRetentionPath({
  required String defaultPath,
  required bool currentIsRetention,
  String? currentPath,
}) {
  final f = File(defaultPath);
  if (!f.existsSync()) return null;
  if (currentIsRetention && currentPath == defaultPath) return null;
  return defaultPath.replaceFirst(
    RegExp(r'\.zip$', caseSensitive: false),
    '_补下留存.zip',
  );
}

bool _copyDir(
  String srcRoot,
  String dstRoot,
  UnpackStats stats, {
  bool isOverride = false,
}) {
  var okAll = true;
  for (final ent in Directory(srcRoot).listSync(recursive: true)) {
    if (ent is File) {
      final rel = ent.path.substring(srcRoot.length);
      if (isOverride) {
        stats.overrides++;
      } else {
        stats.files++;
      }
      try {
        final target = dstRoot + rel;
        File(target).parent.createSync(recursive: true);
        ent.copySync(target);
      } catch (_) {
        stats.errors++;
        okAll = false;
      }
    }
  }
  return okAll;
}

/// 解包统计对象（ok 标记）
class ModpackInfoUnpack {
  final bool ok;
  final int files;
  final int overrides;
  ModpackInfoUnpack({
    required this.ok,
    required this.files,
    required this.overrides,
  });
}

/// 扫描整合包目录内的 mod jar（优先 mods/ 目录）。
List<String> scanModpackMods(String root) {
  final modsDir = '$root${Platform.pathSeparator}mods';
  final base = Directory(modsDir).existsSync() ? modsDir : root;
  final jars = <String>[];
  if (!Directory(base).existsSync()) return jars;
  for (final ent in Directory(base).listSync(recursive: true)) {
    if (ent is File) {
      final name = ent.path.toLowerCase();
      if (name.endsWith('.jar') && !name.endsWith('.jar.backup')) {
        jars.add(ent.path);
      }
    }
  }
  jars.sort();
  return jars;
}

/// 索引里声明但本地不存在的文件，带齐下载所需信息。
/// 合并后的整合包中心用它直接补下 Mod（PCL 下载引擎多源 + 校验）。
class MissingModFile {
  final String path;
  final List<String> urls;
  final int size;
  final String? sha1;

  const MissingModFile({
    required this.path,
    required this.urls,
    this.size = 0,
    this.sha1,
  });
}

/// 与 [modpackMissingMods] 同样语义，但保留全部下载源 / 大小 / SHA1。
List<MissingModFile> modpackMissingFiles(
  String root,
  Map<String, dynamic>? index,
) {
  final missing = <MissingModFile>[];
  if (index == null) return missing;
  final files = index['files'];
  if (files is! List) return missing;
  for (final f in files) {
    if (f is! Map<String, dynamic>) continue;
    final rel = (f['path'] as String? ?? '').replaceAll('\\', '/');
    if (!rel.toLowerCase().endsWith('.jar')) continue;
    final target = safeModpackTarget(root, rel);
    if (target == null || File(target).existsSync()) continue;
    final dl = f['downloads'];
    final urls = dl is List
        ? dl.whereType<String>().toList()
        : <String>[];
    final hashes = f['hashes'];
    missing.add(
      MissingModFile(
        path: rel,
        urls: urls,
        size: (f['fileSize'] as num?)?.toInt() ?? 0,
        sha1: hashes is Map ? hashes['sha1'] as String? : null,
      ),
    );
  }
  return missing;
}

/// 索引里声明但本地不存在的 mod 文件。
/// 返回 [(path, url)]（仅 mrpack 有直链）；保留给旧调用方。
List<(String, String)> modpackMissingMods(
  String root,
  Map<String, dynamic>? index,
) =>
    modpackMissingFiles(root, index)
        .map((m) => (m.path, m.urls.isEmpty ? '' : m.urls.first))
        .toList();

/// 计算文件的 sha1 / sha512 与大小
(Map<String, String>, int) _hashFile(String path) {
  final bytes = File(path).readAsBytesSync();
  final sha1Hex = sha1.convert(bytes).toString();
  final sha512Hex = sha512.convert(bytes).toString();
  return ({'sha1': sha1Hex, 'sha512': sha512Hex}, bytes.length);
}

/// 按本地实际文件重算 modrinth.index.json 的 hashes / fileSize。
/// 返回 (index, updated, added)。
(Map<String, dynamic>?, int, int) updateMrpackIndex(
  String root,
  Map<String, dynamic>? index,
) {
  if (index == null) return (index, 0, 0);
  final files = index['files'] as List? ?? [];
  final known = <String, dynamic>{};
  for (final f in files) {
    if (f is Map<String, dynamic>) {
      known[(f['path'] as String? ?? '').replaceAll('\\', '/')] = f;
    }
  }
  var updated = 0, added = 0;
  for (final f in files) {
    if (f is! Map<String, dynamic>) continue;
    final p = (f['path'] as String? ?? '').replaceAll('\\', '/');
    final target = safeModpackTarget(root, p);
    if (target == null || !File(target).existsSync()) continue;
    final (hashes, size) = _hashFile(target);
    f['hashes'] = hashes;
    f['fileSize'] = size;
    updated++;
  }
  for (final jar in scanModpackMods(root)) {
    final rel = jar.replaceAll('\\', '/');
    final relNorm = rel.contains(root.replaceAll('\\', '/'))
        ? rel.substring(root.replaceAll('\\', '/').length + 1)
        : jar.split(RegExp(r'[\\/]')).last;
    if (known.containsKey(relNorm)) continue;
    final (hashes, size) = _hashFile(jar);
    files.add({
      'path': relNorm,
      'hashes': hashes,
      'env': {'client': 'required', 'server': 'required'},
      'downloads': <dynamic>[],
      'fileSize': size,
    });
    added++;
  }
  index['files'] = files;
  return (index, updated, added);
}

/// 打包时比较路径用：统一分隔符 + Windows 下忽略大小写。
String _normPath(String p) {
  var s = p.replaceAll('\\', '/');
  while (s.endsWith('/') && s.length > 1) {
    s = s.substring(0, s.length - 1);
  }
  return Platform.isWindows ? s.toLowerCase() : s;
}

/// 把目录重新打包成可导入启动器的整合包。
/// 返回 (ok, msg, outPath)。
///
/// [progressCb] 用于向 UI 报告打包进度：(已完成文件数, 总文件数, 阶段名)。
///
/// 内存策略（重要）：用 [ZipFileEncoder] 的流式模式逐个把文件「从磁盘读进
/// 压缩流、立刻写出」，全程只保留单个条目的缓冲（约几 MB）；不再像旧实现
/// 那样把每个文件读成 `ArchiveFile` 攒在内存里再一次性 `encode()`——
/// 1.2 GB 的整合包在旧实现下峰值要吃 2.5 GB 以上（输入 1.2 G + 输出 1.1 G），
/// 机器内存紧张时进程会被系统直接杀掉，表现为「汉化到最后一步突然闪退」。
/// 现在峰值与包体大小无关。
///
/// 先写 `<outPath>.part`，成功后原子改名；失败即删临时文件，不会留下半个
/// 1 GB 的残包，也不会破坏上一次的成品。
/// 把工作目录打包成整合包。
///
/// [kind] 决定包内结构，三种形态对应三类消费者：
///
/// - `mrpack`：Modrinth 规范。文件落在 `overrides/`，索引写
///   `modrinth.index.json`。HMCL / PCL / PrismLauncher / Modrinth App
///   四方的 mrpack 安装器**只**解压 `overrides/` 与 `client-overrides/`，
///   放在根目录的文件它们看不到。
/// - `curseforge`：CurseForge 规范。文件同样落在 `overrides/`
///   ——CF 官方要求「manifest.json 里 `overrides` 字段声明的目录必须存在，
///   内容放在该目录下」。第三方启动器（PrismLauncher / CF 客户端 / HMCL
///   的 CurseModpackProvider）只从 `overrides/` 提取，摊在根目录等于
///   什么都装不上。
/// - `zip`：扁平根目录。用于「完整包」——它没有清单文件，是给
///   PCL「解压即用」准备的形态，不走任何规范。

/// CF 清单裁剪结果：重写后的 manifest.json 字节 + 被剔除的条目数。
class CfManifestPruneResult {
  final List<int> bytes;
  final int removed;
  final int kept;

  const CfManifestPruneResult(this.bytes, this.removed, this.kept);
}

/// 剔除 CF manifest.json 里「包内已有同名文件」的 files[] 条目。
///
/// 背景（详见 [packModpack] 里 kind == 'curseforge' 分支的注释）：
/// CF 清单的 files[] 指向 CDN 上的**原版** Mod，而汉化包 `overrides/mods/`
/// 里是**汉化版** jar，两者文件名完全相同。第三方启动器装包时先按 files[]
/// 联网下载原版，再解 overrides/，谁最后写谁赢 —— PCL 会用 hash 校验判定
/// 「本地文件不是这个 Mod」从而**覆盖掉汉化版**，汉化成果直接归零。
///
/// 修法：包内已有同名文件的条目从 files[] 移除，第三方便只解压 overrides/
/// 不再下载原版；包内确实没有的条目保留在清单里，由第三方照常下载补齐。
///
/// [cfFileNames] 是 `projectID:fileID → 真实文件名` 的映射，来自
/// [CfLinkCache.knownFileNames]。CF 清单本身只有数字 ID，没有文件名，
/// 拿不到映射时**不动清单**（宁可不改，也不能错删导致第三方少装 Mod）。
///
/// 返回 null 表示「无需处理」（清单不存在 / 不是 CF 包 / 无从判断），
/// 调用方应保持原样。
///
/// 裁剪结果**同时写回工作目录的 manifest.json** —— 打包时清单从目录读取，
/// 不写回的话包里仍是旧清单，裁剪等于没做。
CfManifestPruneResult? pruneCfManifestFiles(
  String root,
  Map<String, String> cfFileNames,
) {
  if (cfFileNames.isEmpty) return null;
  final manifestPath = '$root${Platform.pathSeparator}$cfManifest';
  final file = File(manifestPath);
  if (!file.existsSync()) return null;

  Map<String, dynamic> manifest;
  try {
    final decoded = jsonDecode(utf8.decode(file.readAsBytesSync()));
    if (decoded is! Map) return null;
    manifest = decoded.map((k, v) => MapEntry('$k', v));
  } catch (_) {
    return null;
  }

  final rawFiles = manifest['files'];
  if (rawFiles is! List || rawFiles.isEmpty) return null;

  // 收集包内已有的文件名（mods / resourcepacks / shaderpacks 都可能命中
  // CF 清单里的条目 —— CF 清单里资源包、光影包与 Mod 混在一起）。
  final present = <String>{};
  for (final sub in const ['mods', 'resourcepacks', 'shaderpacks']) {
    final dir = Directory('$root${Platform.pathSeparator}$sub');
    if (!dir.existsSync()) continue;
    try {
      for (final e in dir.listSync()) {
        if (e is! File) continue;
        present.add(e.path.split(RegExp(r'[\\/]')).last.toLowerCase());
      }
    } catch (_) {}
  }
  if (present.isEmpty) return null;

  final kept = <dynamic>[];
  var removed = 0;
  for (final entry in rawFiles) {
    if (entry is! Map) {
      kept.add(entry);
      continue;
    }
    final pid = (entry['projectID'] as num?)?.toInt() ??
        int.tryParse('${entry['projectID'] ?? ''}');
    final fid = (entry['fileID'] as num?)?.toInt() ??
        int.tryParse('${entry['fileID'] ?? ''}');
    final name = (pid != null && fid != null)
        ? (cfFileNames['$pid:$fid'] ?? '').trim()
        : '';
    if (name.isNotEmpty && present.contains(name.toLowerCase())) {
      removed++;
      continue;
    }
    kept.add(entry);
  }

  if (removed == 0) return null;

  manifest['files'] = kept;
  final bytes = utf8.encode(
    const JsonEncoder.withIndent('  ').convert(manifest),
  );
  // 写回工作目录：打包时清单从目录读取，不写回等于没裁。
  try {
    file.writeAsBytesSync(bytes);
  } catch (_) {}
  return CfManifestPruneResult(bytes, removed, kept.length);
}

/// 打包分享包时跳过的**顶层目录名**（小写）。
///
/// 口径与完整包导出 [kFullPackExcludedDirs] 一致（日志、崩溃报告、截图、
/// 账号缓存、下载缓存等），另加 `saves`：玩家的存档不属于整合包内容，
/// 分享出去既侵权也泄隐私。
///
/// 只在**顶层**判定：这些目录都挂在游戏根下，若在所有层级生效，
/// `config/<mod>/local/` 这类正常目录会被误伤。
bool isPackPublishExcludedDir(String name) {
  final n = name.toLowerCase();
  return kFullPackExcludedDirs.contains(n) || n == 'saves';
}

/// 打包分享包时跳过的**文件名**（小写），在任意层级生效。
///
/// 与 [isExcludedFullPackFile] 同口径（账号凭据、服务器列表、玩家缓存、
/// `matches.log` 等），再加汉化流水线自己的中间产物：
/// - `*.bak`：手册 / 任务书 / 脚本汉化前的原文件备份；
/// - `*.disabled`：光影语言文件 / 任务书改写前的禁用备份（**仅 mods 之外**，见下）；
/// - `*.tmp_ds`：jar 原地改写的临时件（正常流程会 rename 掉，失败才残留）。
///
/// 这些后缀加载器一律不读，留在包里不影响运行，只是让接收方多出成百上千
/// 个无用文件、体积虚高。
///
/// **例外：`mods/` 下的 `*.jar.disabled` 不跳过。** 那不是流水线产物，而是
/// 整合包作者 / 玩家**刻意禁用**某个 Mod 的状态（PCL、HMCL 都认这个后缀）。
/// 汉化流水线的备份是 `xxx.snbt.disabled`（config）、`xxx.zip.disabled`
/// （shaderpacks），都不在 mods 下；而 jar 汉化的原版备份虽然也叫
/// `xxx.jar.disabled`，但它与「刻意禁用」同名、同目录，无法区分。
///
/// 权衡：宁可多带一个备份文件，也不能把「作者禁用的 Mod」静默丢掉——
/// 实测 TheFool 的 `mods/I18nUpdateMod-3.6.2-all.jar.disabled` 就是这样
/// 在重打包时消失，装出来的包比原包少一个文件。
///
/// [packRelPath] 传该文件在包内的相对路径（`/` 分隔）用于判断所在目录；
/// 只传文件名时按「不在 mods 下」处理，保持旧行为，兼容既有调用。
bool isPackPublishExcludedFile(String name, {String packRelPath = ''}) {
  final n = name.toLowerCase();
  if (isExcludedFullPackFile(n)) return true;
  if (n.endsWith('.bak')) return true;
  if (n.endsWith('.disabled')) {
    // mods 目录里的禁用 Mod 原样保留；其它目录的 .disabled 仍是流水线备份。
    final rel = packRelPath.toLowerCase().replaceAll('\\', '/');
    final dir = rel.contains('/') ? rel.substring(0, rel.lastIndexOf('/')) : '';
    if (dir == 'mods' || dir.endsWith('/mods')) return false;
    return true;
  }
  if (n.endsWith('.tmp_ds')) return true;
  return false;
}

Future<(String?, String)> packModpack(
  String root,
  String outPath, {
  String kind = 'mrpack',
  Map<String, dynamic>? index,
  Map<String, String> cfFileNames = const {},
  void Function(int done, int total, String phase)? progressCb,
}) async {
  final idxBytes = <int>[];
  if (kind == 'mrpack') {
    var idx = index;
    if (idx == null) {
      final p = '$root${Platform.pathSeparator}$mrpackIndex';
      idx = File(p).existsSync() ? _readJsonFile(p) : null;
    }
    idx ??= {
      'formatVersion': 1,
      'game': 'minecraft',
      'versionId': '1.0.0',
      'name': root.split(RegExp(r'[\\/]')).last,
      'files': <dynamic>[],
      'dependencies': <String, dynamic>{},
    };
    final (idx2, _, _) = updateMrpackIndex(root, idx);
    final data = jsonEncode(idx2);
    idxBytes.addAll(
      utf8.encode(const JsonEncoder.withIndent('  ').convert(jsonDecode(data))),
    );
    // 同步写回目录
    try {
      File('$root${Platform.pathSeparator}$mrpackIndex')
          .writeAsBytesSync(idxBytes);
    } catch (_) {}
  } else if (kind == 'curseforge') {
    // CF 格式：汉化包自带的是**汉化版** Mod，而 manifest.json 的 files[]
    // 指向 CurseForge CDN 上的**原版** Mod（projectID/fileID）。
    //
    // 第三方启动器（PrismLauncher / CF 客户端 / HMCL / PCL）装包时都会
    // 先按 files[] 联网下载原版 Mod，再解 overrides/。汉化 jar 与原版 jar
    // **文件名完全相同**（汉化是原地改写 jar，不改名），于是：
    //   · PCL   —— 下载前用 FileChecker 校验 hash，汉化版对不上原版 hash
    //               → 判定「本地不是这个文件」→ 重新下载并**覆盖**汉化版；
    //   · HMCL  —— CurseCompletionTask 先下载原版，ModpackInstallTask 再用
    //               setReplaceExistentFile(true) 覆盖解压 overrides/ → 汉化版赢；
    //   · 顺序随实现而变，谁最后写谁赢 —— 结果不确定。
    //
    // 实测 DeceasedCraft_Beta：317 条 files[] 里 316 条的 fileName 与包内
    // 汉化版 jar 完全同名，只有 1 条（Corgilib）包内确实没有。
    //
    // 修法：把**包内已存在同名文件**的 files[] 条目剔除，让第三方只解压
    // overrides/，不再下载原版。包内没有的条目保留在清单里，第三方照常
    // 下载补齐 —— 这样既保住汉化成果，又不丢 Mod。
    //
    // 剔除依据是 fileName：CF 清单只有数字 ID，文件名要从 CfLinkCache
    // （汉化时解析过直链，缓存里带真实文件名）取。
    final pruned = pruneCfManifestFiles(root, cfFileNames);
    if (pruned != null) {
      try {
        File('$root${Platform.pathSeparator}$cfManifest')
            .writeAsBytesSync(pruned.bytes);
      } catch (_) {}
    }
  }
  var errors = 0;
  var skipped = 0;
  final outFile = File(outPath);
  // 先写 .part，成功后再改名；中途失败不会留下半个大包。
  final tmpPath = '$outPath.part';
  final tmpFile = File(tmpPath);
  final tmpAbs = _normPath(tmpPath);
  final outAbs = _normPath(outPath);
  ZipFileEncoder? encoder;
  var closed = false;
  try {
    outFile.parent.createSync(recursive: true);
    // 上次异常退出的残包先清掉，避免磁盘上留垃圾。
    if (tmpFile.existsSync()) {
      try {
        tmpFile.deleteSync();
      } catch (_) {}
    }
    final enc = ZipFileEncoder();
    encoder = enc;
    enc.create(tmpPath);
    if (idxBytes.isNotEmpty) {
      enc.addArchiveFile(ArchiveFile(mrpackIndex, idxBytes.length, idxBytes));
    }
    // 先把文件列表列出来（只存路径，不读内容）以便算总数与进度；
    // 中间产物与隐私文件在这一步就剔掉，不参与压缩、也不计入总数。
    final files = <File>[];
    for (final f in Directory(root).listSync(recursive: true).whereType<File>()) {
      final rel = f.path
          .substring(root.length)
          .replaceAll('\\', '/')
          .replaceAll(RegExp(r'^/'), '');
      if (kind == 'mrpack' && rel == mrpackIndex) continue;
      // 输出文件若正好落在待打包目录里，必须跳过，否则会把自己打进去
      // （旧实现同样有这个问题，只是没人踩到）。
      final abs = _normPath(f.path);
      if (abs == outAbs || abs == tmpAbs) continue;
      final segs = rel.split('/');
      if (segs.length > 1 && isPackPublishExcludedDir(segs.first)) {
        skipped++;
        continue;
      }
      if (isPackPublishExcludedFile(segs.last, packRelPath: rel)) {
        skipped++;
        continue;
      }
      // 汉化流水线改写 jar 时会把原版另存为 `xxx.jar.disabled`。若同目录还有
      // 同名的 `xxx.jar`，它就是流水线备份而不是「作者刻意禁用」（后者没有
      // 同名的活 jar），打进包会让体积凭空翻一倍、PCL/HMCL 还会多出一条假的
      // 禁用项。只跳过这种「有活体孪生」的备份。
      if (segs.last.toLowerCase().endsWith('.jar.disabled')) {
        final live = f.path.substring(0, f.path.length - '.disabled'.length);
        if (File(live).existsSync()) {
          skipped++;
          continue;
        }
      }
      files.add(f);
    }
    final total = files.length;
    progressCb?.call(
      0,
      total,
      skipped > 0 ? '收集文件（已跳过 $skipped 个中间产物）' : '收集文件',
    );
    var done = 0;
    for (final ent in files) {
      final rel = ent.path
          .substring(root.length)
          .replaceAll('\\', '/')
          .replaceAll(RegExp(r'^/'), '');
      try {
        // mrpack 规范里，实例文件必须放在 overrides/ 下：
        // HMCL / PCL / PrismLauncher 都只解压 /overrides 与 /client-overrides，
        // 放在 zip 根目录的文件它们根本看不到 —— 装出来是空实例（只有游戏本体
        // 和加载器，Mod / config / kubejs 全丢）。而 files[] 里的条目在汉化
        // 流水线里 downloads 为空（本地文件不联网下），第三方启动器同样跳过。
        //
        // CurseForge 规范同理：manifest.json 的 `overrides` 字段声明了
        // 目录名，第三方启动器只从该目录提取内容。摊在根目录时，PrismLauncher
        // / CF 客户端 / HMCL 的 CurseModpackProvider 一个文件都取不到，
        // 装出来只有 CF 清单里的原版 Mod —— 汉化成果（config / kubejs /
        // tacz / customnpcs）全部丢失。
        //
        // 只有 kind == 'zip'（完整包）保持扁平根目录：它没有清单文件，
        // 是给 PCL「解压即用」准备的形态，不走任何规范。
        //
        // 清单文件（manifest.json / modlist.html / modrinth.index.json）
        // 必须留在包根目录 —— CF 与 Modrinth 都要求清单在包根，
        // 塞进 overrides/ 会被当成实例内容解压出去。
        final isRootMeta = rel == 'manifest.json' ||
            rel == 'modlist.html' ||
            rel == 'modrinth.index.json';
        String arcPath;
        if (kind == 'mrpack') {
          arcPath = isRootMeta ? rel : 'overrides/$rel';
        } else if (kind == 'curseforge') {
          arcPath = isRootMeta ? rel : 'overrides/$rel';
        } else {
          arcPath = rel;
        }
        // addFile 内部用 InputFileStream 边读边压边写，不整体载入内存。
        await enc.addFile(ent, arcPath);
      } catch (_) {
        errors++;
      }
      done++;
      progressCb?.call(done, total, '压缩归档');
      // 每个文件后都让出一次事件循环：大 JAR 单个压缩也要几百毫秒，
      // 期间 UI 不能完全冻住（否则会被系统判定「未响应」）。
      await Future<void>.delayed(Duration.zero);
    }
    await enc.close();
    closed = true;
    if (outFile.existsSync()) {
      try {
        outFile.deleteSync();
      } catch (_) {}
    }
    try {
      tmpFile.renameSync(outPath);
    } on FileSystemException {
      // 目标被占用（资源管理器预览、杀软扫描）时改名会失败。此时退化成
      // 流式复制，别让刚花几分钟压好的包白费。
      final sink = outFile.openWrite();
      try {
        await tmpFile.openRead().pipe(sink);
      } finally {
        try {
          await sink.close();
        } catch (_) {}
      }
      try {
        tmpFile.deleteSync();
      } catch (_) {}
    }
  } catch (e) {
    if (encoder != null && !closed) {
      try {
        await encoder.close();
      } catch (_) {}
    }
    try {
      if (tmpFile.existsSync()) tmpFile.deleteSync();
    } catch (_) {}
    return (null, '打包失败：$e');
  }
  // 写操作后置校验：rename / 流式复制都可能被安全软件静默拦下，
  // 此时不复查就会报「已打包」而磁盘上没有可用产物。
  if (!outFile.existsSync() || outFile.lengthSync() <= 0) {
    return (
      null,
      '打包输出校验失败：$outPath 不存在或为空文件，'
          '通常是安全软件拦截写盘，请关闭文档保护后重试',
    );
  }
  return (
    outPath,
    '已打包：$outPath'
        '${skipped > 0 ? '（已跳过 $skipped 个中间产物）' : ''}'
        '${errors > 0 ? '（$errors 个文件打包失败，详见日志）' : ''}',
  );
}
