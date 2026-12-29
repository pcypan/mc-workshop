// 整合包类型、识别结果模型与 detectModpack
// part of 同一 library：共享 modpack.dart 的 import 与私有符号，行为不变。
part of 'modpack.dart';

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
