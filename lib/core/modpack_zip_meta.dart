// zip 内文本/清单读取与普通 zip 元信息推断
// part of 同一 library：共享 modpack.dart 的 import 与私有符号，行为不变。
part of 'modpack.dart';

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
