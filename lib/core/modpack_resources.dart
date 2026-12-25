/// 整合包「缺失资源」分类分析。
///
/// 把一次汉化/安装前需要补全的东西拆成两类，供 UI 分别提醒、分别下载：
///   - 必要依赖类：Minecraft 本体版本 + 加载器（Forge/Fabric/NeoForge/Quilt），
///     没有它游戏根本起不来。对照目标游戏目录里已安装且可启动的实例判断。
///   - Mod 文件类：清单声明但解包目录里没有的 jar。Modrinth 清单自带直链；
///     CurseForge 清单只有 projectID/fileID，需联网解析直链（needsResolve）。
///
/// 本模块只做分析与纯文件判断；真正的下载由 UI 层复用 downloader.dart /
/// net_engine.dart 完成。网络解析函数独立于 Flutter，便于单测。
library;

import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:archive/archive.dart';
import 'package:archive/archive_io.dart';

import 'cf_key_pool.dart';
import 'http_client.dart' show newHttpClient;
import 'jar_utils.dart' show isDisabledModFileName;

// Key 池的实现独立成文件便于单测；对外仍从本模块取，调用方不必知道拆分。
export 'cf_key_pool.dart'
    show CfKeyPool, kCfKeyCooldown, kCommunityCfApiKeys, parseCfApiKeys;
import 'modpack.dart'
    show
        ModpackInfo,
        ModpackKind,
        decodeZipTolerant,
        isMcbbsLoaderOrGameAddon,
        mrpackEnvClient,
        parseFullPackVersionText,
        parseMcbbsAddonId;

/// 一条必要依赖（游戏运行环境）。
class MissingDependency {
  /// 稳定标识，如 `minecraft:1.20.1` / `forge:47.4.6`。
  final String id;
  final String label;
  final String kind; // minecraft / forge / neoforge / fabric / quilt
  final String version;

  /// 目标游戏目录里是否已有匹配且可启动的实例。
  final bool installed;

  const MissingDependency({
    required this.id,
    required this.label,
    required this.kind,
    required this.version,
    required this.installed,
  });

  @override
  String toString() => '$label${installed ? '（已安装）' : '（缺失）'}';
}

/// 一个待下载的 Mod 文件。
class MissingModResource {
  /// 稳定标识：mrpack 用相对路径，CF 用 `cf:projectID:fileID`。
  final String key;
  final String label;

  /// 直链列表（mrpack 有；CF 解析后才有）。空表示需联网解析。
  final List<String> urls;
  final int size;
  final String? sha1;

  /// true = CurseForge 清单项，只有 projectID/fileID，需联网解析直链。
  final bool needsResolve;
  final int projectId;
  final int fileId;

  /// 下载到解包目录下的相对路径。
  final String relativePath;

  /// Modrinth 客户端环境标记：required / optional。
  /// optional 不自动下载，单列在报告的 optionalMods 中供提示。
  final String env;

  /// 清单是否声明为必需。CurseForge files[].required=false 的项
  /// 与 Modrinth env=optional 等同对待：按 PCL 逻辑不自动安装。
  final bool isRequired;

  const MissingModResource({
    required this.key,
    required this.label,
    required this.urls,
    this.size = 0,
    this.sha1,
    this.needsResolve = false,
    this.projectId = 0,
    this.fileId = 0,
    required this.relativePath,
    this.env = 'required',
    this.isRequired = true,
  });

  bool get hasUrl => urls.isNotEmpty;

  @override
  String toString() => '$label${needsResolve ? '（需解析直链）' : ''}';
}

/// 整合包资源分析结果。
class ModpackResourceReport {
  /// 必要依赖（MC 版本 + 加载器）。installed 为 true 的不算缺失。
  final List<MissingDependency> dependencies;

  /// 待下载的 Mod 文件（清单声明、本地缺失）。
  final List<MissingModResource> mods;

  /// client=optional 的 Mod：不自动下载，仅提示用户按需处理。
  final List<MissingModResource> optionalMods;

  /// 清单声明的 Mod 总数。
  final int declaredModCount;

  /// 解包目录里实际存在的 jar 数（0 = 未解包或没有）。
  final int localModCount;

  const ModpackResourceReport({
    this.dependencies = const [],
    this.mods = const [],
    this.optionalMods = const [],
    this.declaredModCount = 0,
    this.localModCount = 0,
  });

  List<MissingDependency> get missingDependencies =>
      dependencies.where((d) => !d.installed).toList();

  bool get hasMissingDependency => missingDependencies.isNotEmpty;
  bool get hasMissingMod => mods.isNotEmpty;
  bool get hasAnyMissing => hasMissingDependency || hasMissingMod;

  int get needResolveCount => mods.where((m) => m.needsResolve).length;
}

/// 归一化加载器名：'forge-47.4.6' / 'Forge 47.4.6' / 'neoforge' → 小写 kind。
String normalizeLoaderKind(String text) {
  final s = text.toLowerCase();
  if (s.contains('neoforge')) return 'neoforge';
  if (s.contains('forge')) return 'forge';
  if (s.contains('fabric')) return 'fabric';
  if (s.contains('quilt')) return 'quilt';
  return 'vanilla';
}

/// 从文本里取加载器版本号：优先最后一个 x.y[.z] 形式，其次末段。
String extractLoaderVersion(String text) {
  final matches = RegExp(r'\d+(?:\.\d+){1,4}').allMatches(text).toList();
  if (matches.isNotEmpty) return matches.last.group(0)!;
  final t = text.trim();
  final i = t.lastIndexOf(RegExp(r'[\s\-_]'));
  return i >= 0 && i < t.length - 1 ? t.substring(i + 1) : '';
}

/// 目标游戏目录里是否已有能跑 [mcVersion] 的实例（含带加载器的实例）。
///
/// Forge/Fabric 实例通过 `inheritsFrom` 指向原版版本，同样提供了 MC 本体，
/// 因此 MC 依赖的判定不能限定 loaderKind，否则装了 Forge 仍会误报缺 MC。
bool gameRootHasMcVersion(String gameRoot, String mcVersion) =>
    _scanGameRoot(gameRoot).any((e) => e.$1 == mcVersion);

/// 目标游戏目录里是否已有 [mcVersion] + [loaderKind]/[loaderVersion] 的可启动实例。
///
/// 不 import launcher/instance.dart 以避免 core → launcher 的反向依赖：
/// 直接读 `versions/<id>/<id>.json`，判断 client.jar 存在。这里的目的是
/// 「提醒 + 决定要不要下载」，宁可保守报缺失（用户点按钮会补齐），
/// 也不把坏实例当成已就绪。
bool gameRootHasEnvironment(
  String gameRoot,
  String mcVersion,
  String loaderKind,
  String loaderVersion,
) {
  if (loaderKind == 'vanilla') {
    return _scanGameRoot(gameRoot).any((e) =>
        e.$1 == mcVersion && e.$2 == 'vanilla' && e.$3);
  }
  return _scanGameRoot(gameRoot).any((e) =>
      e.$1 == mcVersion &&
      e.$2 == loaderKind &&
      (loaderVersion.isEmpty || e.$4.contains(loaderVersion)) &&
      e.$3);
}

/// PCL/HMCL 完整包解包目录里是否已自带 [mcVersion] + [loaderKind] 环境。
///
/// 完整包的版本 json 常没有 `inheritsFrom`，MC/加载器版本藏在 libraries
/// 版本串里，所以先按普通 gameRoot 规则扫，再用 [parseFullPackVersionText]
/// 从版本 json 文本中识别。用于「一键汉化只处理包内文件」的场景：
/// 包内已有环境时不需要再补下原版资源文件。
bool packRootHasEnvironment(
  String packRoot,
  String mcVersion,
  String loaderKind,
  String loaderVersion,
) {
  if (packRoot.trim().isEmpty || mcVersion.trim().isEmpty) return false;
  // 完整包解包后常见两种结构：
  //   work/<包名>/versions/...            （无顶层文件夹）
  //   work/<包名>/<包名>/.minecraft/versions/...（zip 内带顶层文件夹，沉浸战斗即此类）
  // _unpackDir 指向 work/<包名>，所以要把一层子目录也纳入探测。
  final bases = <String>[
    packRoot,
    '$packRoot${Platform.pathSeparator}.minecraft',
  ];
  final rootDir = Directory(packRoot);
  if (rootDir.existsSync()) {
    for (final entity in rootDir.listSync()) {
      if (entity is! Directory) continue;
      bases
        ..add(entity.path)
        ..add('${entity.path}${Platform.pathSeparator}.minecraft');
    }
  }
  for (final base in bases) {
    if (gameRootHasEnvironment(base, mcVersion, loaderKind, loaderVersion)) {
      return true;
    }
    final versionsDir = Directory('$base${Platform.pathSeparator}versions');
    if (!versionsDir.existsSync()) continue;
    for (final entity in versionsDir.listSync()) {
      if (entity is! Directory) continue;
      for (final file in entity.listSync()) {
        if (file is! File || !file.path.toLowerCase().endsWith('.json')) {
          continue;
        }
        try {
          final meta = parseFullPackVersionText(file.readAsStringSync());
          if (meta == null || meta.mcVersion != mcVersion) continue;
          if (loaderKind == 'vanilla') return true;
          if (normalizeLoaderKind(meta.loader) != loaderKind) continue;
          if (loaderVersion.isEmpty ||
              meta.loader.contains(loaderVersion) ||
              meta.loader.contains('-$loaderVersion')) {
            return true;
          }
        } catch (_) {}
      }
    }
  }
  return false;
}

/// 未解包的 PCL/HMCL 完整包 zip 里是否已自带 [mcVersion] + [loaderKind] 环境。
///
/// 选中 zip 后、解包前就要正确显示「依赖已齐」，否则识别面板明明显示了
/// forge-47.4.6，资源卡却又报缺 Forge，并误导一键汉化去下 3600 个原版资源。
/// 只流式读 zip 中央目录 + 解压体积很小的版本 json，不把 1~2 GB 整包读进内存。
bool zipPackHasEnvironment(
  String archivePath,
  String mcVersion,
  String loaderKind,
  String loaderVersion,
) {
  if (archivePath.trim().isEmpty || mcVersion.trim().isEmpty) return false;
  if (!File(archivePath).existsSync()) return false;
  final input = InputFileStream(archivePath);
  try {
    final zip = decodeZipTolerant(input);
    // ArchiveFile.content 可能是惰性读取：必须在 input 关闭前读完，
    // 否则有些包会读到空内容，临时文件也可能因句柄未释放而无法删除。
    for (final f in zip.files) {
      final parts = f.name.replaceAll('\\', '/').toLowerCase().split('/');
      final vi = parts.indexOf('.minecraft');
      if (vi < 0 || parts.length < vi + 4 || parts[vi + 1] != 'versions') {
        continue;
      }
      if (!parts.last.endsWith('.json')) continue;
      try {
        final meta = parseFullPackVersionText(
          utf8.decode(f.content, allowMalformed: true),
        );
        if (meta == null || meta.mcVersion != mcVersion) continue;
        if (loaderKind == 'vanilla') return true;
        if (normalizeLoaderKind(meta.loader) != loaderKind) continue;
        if (loaderVersion.isEmpty ||
            meta.loader.contains(loaderVersion) ||
            meta.loader.contains('-$loaderVersion')) {
          return true;
        }
      } catch (_) {}
    }
    return false;
  } catch (_) {
    return false;
  } finally {
    input.close();
  }
}

/// 在后台 isolate 判定未解包完整包是否自带环境，避免 1~2 GB 包的
/// 中央目录解析卡住 UI 主线程。Isolate.run 只接受单个参数，用 Record 打包。
Future<bool> zipPackHasEnvironmentInIsolate(
  String archivePath,
  String mcVersion,
  String loaderKind,
  String loaderVersion,
) => Isolate.run(() => zipPackHasEnvironment(
      archivePath,
      mcVersion,
      loaderKind,
      loaderVersion,
    ));

/// 解包目录里真正存放 Mod 的目录（只探测一层，不做全量遍历）。
///
/// 整合包解包后 mods 的位置并不统一，实测至少四种：
///   `<root>/mods`、`<root>/.minecraft/mods`、
///   `<root>/<包名>/mods`、`<root>/<包名>/.minecraft/mods`
/// 最后一种来自「zip 内自带顶层文件夹」的完整包（沉浸战斗即此类）。
/// 旧实现只认第一种，于是这类包的 Mod 全被判缺失，补下时又往
/// `<root>/mods` 写一份，同一 Mod 出现两个版本，游戏直接崩。
List<Directory> findModsDirs(String root) {
  final out = <Directory>[];
  final seen = <String>{};
  void add(String path) {
    final d = Directory(path);
    if (!d.existsSync()) return;
    if (!seen.add(path.toLowerCase())) return;
    out.add(d);
  }

  final r = root.trim();
  if (r.isEmpty) return out;
  final sep = Platform.pathSeparator;
  add([r, 'mods'].join(sep));
  add([r, '.minecraft', 'mods'].join(sep));
  final rootDir = Directory(r);
  if (rootDir.existsSync()) {
    try {
      for (final e in rootDir.listSync()) {
        if (e is! Directory) continue;
        final name = e.path.split(RegExp(r'[\\/]')).last;
        // 跳过明显的非包目录，省掉无意义的 existsSync。
        if (name == 'mods' || name == 'libraries' || name == 'assets') continue;
        add([e.path, 'mods'].join(sep));
        add([e.path, '.minecraft', 'mods'].join(sep));
      }
    } catch (_) {}
  }
  return out;
}

/// 当前该用的 mods 目录：优先 `<root>/mods`，否则第一个探测到的。
///
/// 返回 null 表示解包目录里还没有 mods（未解包 / 空目录），调用方按
/// `<root>/mods` 兜底。
Directory? primaryModsDir(String root) {
  final dirs = findModsDirs(root);
  if (dirs.isEmpty) return null;
  final sep = Platform.pathSeparator;
  final standard = '$root$sep${'mods'}'.toLowerCase();
  for (final d in dirs) {
    if (d.path.toLowerCase() == standard) return d;
  }
  return dirs.first;
}

/// 把整合包内的相对路径（如 `mods/x.jar`）解析成解包目录下的真实落点。
///
/// 包内带顶层文件夹时，Mod 实际在 `<root>/<包名>/mods/x.jar`，直接拼
/// `<root>/mods/x.jar` 会多写出一份副本。
String resolvePackModPath(String root, String rel) {
  final sep = Platform.pathSeparator;
  final norm = rel.replaceAll('\\', '/');
  final rest = norm.toLowerCase().startsWith('mods/')
      ? norm.substring('mods/'.length)
      : norm;
  final dir = primaryModsDir(root);
  if (dir == null) {
    return '$root$sep${norm.replaceAll('/', sep)}';
  }
  return '${dir.path}$sep${rest.replaceAll('/', sep)}';
}

/// 解包目录里已存在的 Mod 文件名（小写 basename 集合）。
Set<String> localModFileNames(String root) {
  final out = <String>{};
  for (final dir in findModsDirs(root)) {
    try {
      for (final f in dir.listSync(recursive: true)) {
        if (f is! File) continue;
        final name = f.path.split(RegExp(r'[\\/]')).last.toLowerCase();
        if (!name.endsWith('.jar')) continue;
        if (isDisabledModFileName(name)) continue;
        out.add(name);
      }
    } catch (_) {}
  }
  return out;
}

/// Mod 文件名的严格归一化：去掉扩展名与加载器段。
///
/// 同一个文件在不同来源里可能写成 `jei-1.20.1-15.2.0.27.jar` 或
/// `jei-1.20.1-forge-15.2.0.27.jar`，只差一个加载器段；归一化后相同
/// 即视为同一个 jar。版本段仍参与比较，避免把旧版本误当成新版本跳过。
String modNameKey(String fileName) {
  var s = fileName.replaceAll('\\', '/').split('/').last.toLowerCase();
  if (s.endsWith('.jar')) s = s.substring(0, s.length - 4);
  s = s.replaceAll(
    RegExp(r'[-_.](forge|fabric|neoforge|quilt)(?=[-_.]|$)'),
    '',
  );
  return s;
}

/// slug / 文件名的比较键：只留字母数字，忽略 `-`、`_`、`.` 的差异。
String _slugKey(String s) => s.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]'), '');

/// 本地 jar 里是否已有 [slug] 对应的 Mod：按文件名首段（项目名）比对。
///
/// CurseForge 的文件名一般以项目 slug 开头（`jei-1.20.1-forge-15.2.0.27.jar`），
/// 首段相同即视为同一个 Mod。`create` 与 `createaddition` 首段不同，
/// 不会互相误判成「已有」。
bool _localHasSlug(Set<String> jarNames, String slug) {
  final target = _slugKey(slug);
  if (target.isEmpty) return false;
  for (final n in jarNames) {
    final head = modNameKey(n).split('-').first;
    if (_slugKey(head) == target) return true;
  }
  return false;
}

/// 解包目录里已存在的 Mod 文件路径（供读元数据用）。
List<String> localModJarPaths(String root) {
  final out = <String>[];
  for (final dir in findModsDirs(root)) {
    try {
      for (final f in dir.listSync(recursive: true)) {
        if (f is! File) continue;
        final name = f.path.split(RegExp(r'[\\/]')).last.toLowerCase();
        if (!name.endsWith('.jar')) continue;
        if (isDisabledModFileName(name)) continue;
        out.add(f.path);
      }
    } catch (_) {}
  }
  return out;
}

/// 读 jar 自身声明的 modId（fabric.mod.json 的 id / mods.toml 的 modId）。
///
/// CurseForge 清单只有数字 ID，国内整合包又常把 jar 改成中文名，
/// 文件名既对不上 slug 也对不上原名 —— 只有 jar 内部的 modId 是可靠的。
/// 用流式解码只读中央目录与小体积元数据，几百个 jar 也只需秒级。
String readSelfModId(String jarPath) {
  InputFileStream? input;
  try {
    input = InputFileStream(jarPath);
    final zip = decodeZipTolerant(input);
    // fabric 优先：同一 jar 可能同时带两套元数据，fabric 的 id 更直接。
    for (final f in zip.files) {
      if (!f.name.toLowerCase().endsWith('fabric.mod.json')) continue;
      final m = RegExp(r'"id"\s*:\s*"([^"]+)"')
          .firstMatch(utf8.decode(f.content, allowMalformed: true));
      if (m != null) return m.group(1)!.trim().toLowerCase();
    }
    for (final f in zip.files) {
      final lower = f.name.toLowerCase();
      if (!lower.endsWith('mods.toml')) continue;
      final m = RegExp(r'modId\s*=\s*"([^"]+)"')
          .firstMatch(utf8.decode(f.content, allowMalformed: true));
      if (m != null) return m.group(1)!.trim().toLowerCase();
    }
  } catch (_) {
  } finally {
    try {
      input?.close();
    } catch (_) {}
  }
  return '';
}

/// 本地可复用 Mod 的索引：汉化页判「缺不缺」、安装判「要不要下」，
/// 两边必须用同一套口径，否则会出现「汉化页说已齐、安装又下一遍」，
/// 或者同一个 Mod 两个文件名并存导致 modId 冲突。
///
/// 判定顺序由强到弱：
///   1. 完整文件名（basename）相同；
///   2. 身份键相同（[modNameKey]，忽略 forge / fabric 等加载器段）；
///   3. CurseForge 项目 slug 与文件名首段相同；
///   4. jar 内声明的 modId 相同（读元数据，前三级都没命中时才触发）。
///
/// [acceptResized] 默认为 true：汉化会改写 jar，大小与清单不再一致，
/// 但仍是同一个 Mod。重装时应当复用它，而不是按清单 hash 重下把汉化覆盖掉。
class LocalModIndex {
  LocalModIndex._(this._byName, this._byKey, this._bySlug, this._jarPaths);

  final Map<String, String> _byName;
  final Map<String, String> _byKey;
  final Map<String, String> _bySlug;
  final List<String> _jarPaths;
  Map<String, String>? _byModId;

  /// 扫描一组目录。每项可以是游戏根、解包目录，也可以是 mods 目录本身，
  /// 内部统一用 [findModsDirs] 展开（mods / .minecraft/mods / <包名>/mods）。
  static LocalModIndex scan(Iterable<String> roots) {
    final byName = <String, String>{};
    final byKey = <String, String>{};
    final bySlug = <String, String>{};
    final jarPaths = <String>[];
    final seenDirs = <String>{};

    void addDir(Directory dir) {
      if (!seenDirs.add(dir.path.toLowerCase())) return;
      try {
        for (final f in dir.listSync(recursive: true)) {
          if (f is! File) continue;
          final name = f.path.split(RegExp(r'[\\/]')).last.toLowerCase();
          if (!name.endsWith('.jar')) continue;
          if (isDisabledModFileName(name)) continue;
          byName.putIfAbsent(name, () => f.path);
          final key = modNameKey(name);
          byKey.putIfAbsent(key, () => f.path);
          final head = key.split('-').first;
          if (head.isNotEmpty) {
            bySlug.putIfAbsent(_slugKey(head), () => f.path);
          }
          jarPaths.add(f.path);
        }
      } catch (_) {
        // 单个目录不可读（权限 / 移动盘）不影响其它来源。
      }
    }

    for (final root in roots) {
      final r = root.trim();
      if (r.isEmpty) continue;
      final isModsDir =
          r.split(RegExp(r'[\\/]')).last.toLowerCase() == 'mods';
      if (isModsDir) {
        addDir(Directory(r));
      } else {
        for (final d in findModsDirs(r)) {
          addDir(d);
        }
      }
    }
    return LocalModIndex._(byName, byKey, bySlug, jarPaths);
  }

  bool get isEmpty => _byName.isEmpty;

  int get count => _byName.length;

  /// 本地已有的 Mod 文件名（小写 basename，不含 .disabled）。
  Set<String> get fileNames => _byName.keys.toSet();

  /// 本地已有的 jar 绝对路径（供读元数据 / 直接复制）。
  List<String> get jarPaths => List<String>.unmodifiable(_jarPaths);

  String? _pick(String? path, int size, bool acceptResized) {
    if (path == null) return null;
    if (size <= 0 || acceptResized) return path;
    try {
      return File(path).lengthSync() == size ? path : null;
    } catch (_) {
      return null;
    }
  }

  /// 按清单里的相对路径（`mods/xxx.jar`）找本地可复用的 jar。
  ///
  /// [slug] 仅在 CurseForge 清单（没有文件名）时传，用于按项目名首段比对。
  /// [size] 为清单声明大小；[acceptResized] 为 false 时要求大小一致。
  String? find(
    String relPath, {
    String slug = '',
    int size = 0,
    bool acceptResized = true,
  }) {
    final base =
        relPath.replaceAll('\\', '/').split('/').last.trim().toLowerCase();
    if (base.isEmpty) return null;
    final exact = _pick(_byName[base], size, acceptResized);
    if (exact != null) return exact;
    final byKey = _pick(_byKey[modNameKey(base)], size, acceptResized);
    if (byKey != null) return byKey;
    if (slug.isNotEmpty) {
      final bySlug = _bySlug[_slugKey(slug)];
      if (bySlug != null) return bySlug;
    }
    return null;
  }

  /// 按 jar 内声明的 modId 找本地文件（文件名被改成中文时的最后一道）。
  String? findByModId(String modId) {
    final id = modId.trim().toLowerCase();
    if (id.isEmpty) return null;
    _byModId ??= () {
      final map = <String, String>{};
      for (final p in _jarPaths) {
        final self = readSelfModId(p);
        if (self.isNotEmpty) map.putIfAbsent(self, () => p);
      }
      return map;
    }();
    return _byModId![id];
  }
}

/// 清单里的某个 Mod 是否已随包存在（zip 未解包时也能判断）。
/// [zipJars] 来自 `ModpackInfo.archiveJars`；`overrides/mods/` 与带顶层
/// 文件夹的路径用「后缀匹配」覆盖，避免为层级差异各写一套规则。
bool _zipHasMod(List<String> zipJars, String rel) {
  final lower = rel.replaceAll('\\', '/').toLowerCase();
  final base = lower.split('/').last;
  for (final j in zipJars) {
    if (j == lower) return true;
    if (j.endsWith('/$lower')) return true;
    if (j.endsWith('/$base')) return true;
  }
  return false;
}

/// 扫描游戏目录，返回每条 (mcVersion, loaderKind, 有 client.jar, 版本标识文本)。
List<(String, String, bool, String)> _scanGameRoot(String gameRoot) {
  if (gameRoot.isEmpty) return const [];
  final versionsDir = Directory('$gameRoot${Platform.pathSeparator}versions');
  if (!versionsDir.existsSync()) return const [];
  final out = <(String, String, bool, String)>[];
  for (final e in versionsDir.listSync()) {
    if (e is! Directory) continue;
    final id = e.path.split(Platform.pathSeparator).last;
    final jsonFile = File('${e.path}${Platform.pathSeparator}$id.json');
    if (!jsonFile.existsSync()) continue;
    Map<String, dynamic> doc;
    try {
      doc = jsonDecode(jsonFile.readAsStringSync()) as Map<String, dynamic>;
    } catch (_) {
      continue;
    }
    final inherits = doc['inheritsFrom'] as String?;
    final declaredMc = inherits ?? '${doc['id'] ?? ''}';
    final versionId = '${doc['id'] ?? ''}';
    final instKind = normalizeLoaderKind('$versionId ${inherits ?? ''}');
    // Forge/NeoForge/Fabric 的 client.jar 不一定在加载器自己的版本目录里：
    // 常见布局是继承父版本，jar 放在 `versions/<inheritsFrom>/` 下（或由
    // json 的 `jar` 字段指定）。只查当前目录会把装好的 Forge 实例误判成
    // 「没客户端 jar → 依赖缺失」，导致重复补下。
    final jarField = '${doc['jar'] ?? ''}'.trim();
    final jarId = jarField.isNotEmpty
        ? jarField
        : (inherits != null && inherits.isNotEmpty ? inherits : versionId);
    final sep = Platform.pathSeparator;
    final hasJar = File('${e.path}$sep$versionId.jar').existsSync() ||
        File('${e.path}$sep$id.jar').existsSync() ||
        File('${versionsDir.path}$sep$jarId$sep$jarId.jar').existsSync();
    out.add((declaredMc, instKind, hasJar, '$inherits $versionId'));
  }
  return out;
}

/// 分析整合包缺失资源。
///
/// [unpackDir] 已解包目录（可为空）：用于精确判断 Modrinth mod 是否已下载、
/// 以及统计本地 jar 数。[gameRoot] 目标游戏目录：用于判断必要依赖是否已装。
/// [archivePath] 原始整合包文件（可为空）：未解包时直接读 zip 内版本 json，
/// 避免完整包在选择文件后就被误判为缺依赖。
ModpackResourceReport analyzeModpackResources({
  required ModpackInfo info,
  String unpackDir = '',
  String gameRoot = '',
  String archivePath = '',
  Map<String, String> cfFileNames = const {},
}) {
  final deps = <MissingDependency>[];
  final mc = info.mcVersion.trim();
  final loaderText = info.loader.trim();
  final loaderKind = normalizeLoaderKind(loaderText);
  final loaderVer = loaderKind == 'vanilla' ? '' : extractLoaderVersion(loaderText);

  // 完整包（PCL/HMCL）自带版本环境时，汉化只需处理包内文件，不需要
  // 再按目标安装目录判定为缺依赖并下载原版资源。
  final packReady =
      packRootHasEnvironment(unpackDir, mc, loaderKind, loaderVer) ||
      zipPackHasEnvironment(archivePath, mc, loaderKind, loaderVer);

  if (mc.isNotEmpty) {
    deps.add(MissingDependency(
      id: 'minecraft:$mc',
      label: 'Minecraft $mc',
      kind: 'minecraft',
      version: mc,
      installed: gameRootHasMcVersion(gameRoot, mc) || packReady,
    ));
  }
  if (loaderKind != 'vanilla') {
    deps.add(MissingDependency(
      id: '$loaderKind:$loaderVer',
      label: '${loaderKind[0].toUpperCase()}${loaderKind.substring(1)}'
          '${loaderVer.isNotEmpty ? ' $loaderVer' : ''}',
      kind: loaderKind,
      version: loaderVer,
      installed:
          gameRootHasEnvironment(gameRoot, mc, loaderKind, loaderVer) ||
          packReady,
    ));
  }

  final mods = <MissingModResource>[];
  final optionalMods = <MissingModResource>[];
  final index = info.index;
  final files = index == null ? null : index['files'];
  // 本地已有 Mod：用统一索引（文件名 / 身份键 / slug / modId），
  // 与整合包安装共用同一套判定，避免两边口径不一致。
  final local = LocalModIndex.scan([unpackDir]);
  final localNames = local.fileNames;
  final zipJars = info.archiveJars;
  // 解包目录 + zip 内的 jar 名并集：CF 侧只有 slug，按文件名判断时两者都要看。
  final allJarNames = <String>{
    ...localNames,
    for (final j in zipJars) j.split('/').last,
  };
  final localCount = allJarNames.length;

  bool alreadyLocal(String rel) {
    if (local.find(rel) != null) return true;
    return _zipHasMod(zipJars, rel);
  }

  if (info.kind == ModpackKind.mrpack && files is List) {
    for (final f in files.whereType<Map<String, dynamic>>()) {
      final rel = (f['path'] as String? ?? '').replaceAll('\\', '/');
      if (!rel.toLowerCase().endsWith('.jar')) continue;
      // PCL 同款 env 语义：client=unsupported 静默跳过，optional 不自动下载。
      final env = mrpackEnvClient(f);
      if (env == 'unsupported') continue;
      // 包内已自带（含 zip 未解包时的 overrides）就不算缺失。
      if (alreadyLocal(rel)) continue;
      final dl = f['downloads'];
      final urls = dl is List ? dl.whereType<String>().toList() : <String>[];
      final hashes = f['hashes'];
      final res = MissingModResource(
        key: rel,
        label: rel.split('/').last,
        urls: urls,
        size: (f['fileSize'] as num?)?.toInt() ?? 0,
        sha1: hashes is Map ? hashes['sha1'] as String? : null,
        relativePath: rel,
        env: env,
      );
      if (env == 'optional') {
        optionalMods.add(res);
      } else {
        mods.add(res);
      }
    }
  } else if (info.kind == ModpackKind.curseforge && files is List) {
    for (final f in files.whereType<Map<String, dynamic>>()) {
      final pid = (f['projectID'] as num?)?.toInt() ?? 0;
      final fid = (f['fileID'] as num?)?.toInt() ?? 0;
      if (pid == 0 || fid == 0) continue;
      // CF 清单只有数字 ID，没有文件名。两条来源可判断「包内已自带」：
      // ① 解析过直链的条目，cf_link_cache 里已有真实文件名；
      // ② 导出包自带 modlist.html，fileID 能对回项目 slug。
      final known = cfFileNames['$pid:$fid']?.trim() ?? '';
      if (known.isNotEmpty && alreadyLocal('mods/$known')) continue;
      final slug = info.cfFileSlugs[fid];
      if (slug != null &&
          (local.find('mods/$slug.jar', slug: slug) != null ||
              _localHasSlug(allJarNames, slug))) {
        continue;
      }
      // PCL 同款语义：required:false 的 Mod 不自动下载，单列供用户选择。
      // 缺省按 required=true 处理（老清单可能没这个字段）。
      final required = f['required'] != false;
      final res = MissingModResource(
        key: 'cf:$pid:$fid',
        label: 'CurseForge #$pid / $fid',
        urls: const [],
        needsResolve: true,
        projectId: pid,
        fileId: fid,
        relativePath: 'mods/$pid-$fid.jar',
        isRequired: required,
      );
      if (required) {
        mods.add(res);
      } else {
        optionalMods.add(res);
      }
    }
  } else if (info.kind == ModpackKind.mcbbs) {
    // MCBBS 的远端 Mod 在 addons[] 里：id 形如 "238222:4576555"，同样是
    // CurseForge 文件引用，安装时按 projectID/fileID 解析直链。旧实现只认
    // mrpack / CurseForge，MCBBS 包在汉化页永远显示 0 个待补 Mod。
    final addons = index == null ? null : index['addons'];
    if (addons is List) {
      for (final e in addons.whereType<Map>()) {
        final id = e['id'];
        // game / forge / fabric-loader 是版本与加载器声明，不是 Mod。
        if (isMcbbsLoaderOrGameAddon(id)) continue;
        final pair = parseMcbbsAddonId(id);
        if (pair == null) continue;
        final pid = pair.$1;
        final fid = pair.$2;
        final known = cfFileNames['$pid:$fid']?.trim() ?? '';
        if (known.isNotEmpty && alreadyLocal('mods/$known')) continue;
        final slug = info.cfFileSlugs[fid];
        if (slug != null &&
            (local.find('mods/$slug.jar', slug: slug) != null ||
                _localHasSlug(allJarNames, slug))) {
          continue;
        }
        final required = e['required'] != false;
        final res = MissingModResource(
          key: 'cf:$pid:$fid',
          label: 'CurseForge #$pid / $fid',
          urls: const [],
          needsResolve: true,
          projectId: pid,
          fileId: fid,
          relativePath: 'mods/$pid-$fid.jar',
          isRequired: required,
        );
        if (required) {
          mods.add(res);
        } else {
          optionalMods.add(res);
        }
      }
    }
  }
  return ModpackResourceReport(
    dependencies: deps,
    mods: mods,
    optionalMods: optionalMods,
    declaredModCount: info.modCount,
    localModCount: localCount,
  );
}

const String _cfApi = 'https://mod.mcimirror.top/curseforge/v1';
const String _cfOfficialApi = 'https://api.curseforge.com/v1';

/// 可选的 CurseForge API Key：镜像没同步到新文件时用它回退官方 API。
/// 通过环境变量 CURSEFORGE_API_KEY 提供；未设置时只走公益镜像。
/// 支持一次给多枚（换行 / 逗号 / 分号分隔），解析见 [parseCfApiKeys]。
String cfApiKeyFromEnv() => Platform.environment['CURSEFORGE_API_KEY']?.trim() ?? '';

String _cfApiKeyOverride = '';

/// 社区公开 Key（Prism Launcher 等开源启动器文档直接给出、从官方客户端提取）。
/// 官方并不发放"公共 Key"，但这一枚长期公开可用，实测能解析镜像没同步的新文件。
/// 仅作零配置兜底：用户自己的 Key（设置页/环境变量）永远优先。
/// 风险：它不属于本项目，可能被 CF 吊销；失效时自动降级为手动下载链接提示。
const String kCommunityCfApiKey = r'$2a$10$bL4bIL5pUWqfcO7KQtnMReakwtfHbNKh6v1uTpKlzhwoueEJQnPnm';

/// 生效中的 Key 池：用户 Key（可多枚）在前，内置公开 Key 兜底在后。
/// 解析类请求撞 429 就换下一枚，不必再傻等同一枚 Key 的冷却窗口。
CfKeyPool _cfKeyPool = CfKeyPool(kCommunityCfApiKeys);

CfKeyPool get cfApiKeyPool => _cfKeyPool;

/// 设置页/启动流程注入 Key；未注入时回落到环境变量。
///
/// 内容没变时不重建池——设置页任何字段改动都会触发一次 `_persist`，
/// 若无条件重建，冷却与失效记录会被反复清掉，限流又开始往同一枚 Key 上撞。
void configureCurseForgeApiKey(String key) {
  final next = key.trim();
  if (next == _cfApiKeyOverride && _cfKeyPool.total > 0) return;
  _cfApiKeyOverride = next;
  _rebuildCfKeyPool();
}

void _rebuildCfKeyPool() {
  final raw = _cfApiKeyOverride.isNotEmpty ? _cfApiKeyOverride : cfApiKeyFromEnv();
  final custom = parseCfApiKeys(raw);
  _cfKeyPool = CfKeyPool(<String>[...custom, ...kCommunityCfApiKeys]);
}

/// 当前应使用的 Key；全部失效时返回空串（调用方据此跳过官方 API）。
String currentCurseForgeApiKey() => _cfKeyPool.current() ?? '';

/// 重新解析 Key（用户点了「重试」/改完 Key 后清掉冷却与失效标记）。
void resetCurseForgeApiKeys() {
  _rebuildCfKeyPool();
}

/// CurseForge 文件页链接：用于补下失败时给用户手动下载。
/// 有 slug 时给出规范 URL；拿不到 slug 时退化为站内搜索页（仍然可点）。
String cfFilePageUrl(int projectId, int fileId, {String? slug}) {
  final s = slug?.trim() ?? '';
  if (s.isNotEmpty) {
    return 'https://www.curseforge.com/minecraft/mc-mods/$s/files/$fileId';
  }
  return 'https://www.curseforge.com/minecraft/search?class=mc-mods&search=$projectId';
}

/// 解析出的 CurseForge Mod 下载信息。
class CfModLink {
  final String fileName;
  final String url;
  final int size;

  const CfModLink({
    required this.fileName,
    required this.url,
    required this.size,
  });

  Map<String, dynamic> toJson() => {
        'fileName': fileName,
        'url': url,
        'size': size,
      };

  factory CfModLink.fromJson(Map<String, dynamic> j) => CfModLink(
        fileName: '${j['fileName'] ?? ''}',
        url: '${j['url'] ?? ''}',
        size: (j['size'] as num?)?.toInt() ?? 0,
      );
}

/// CurseForge 直链解析缓存：把 (projectID,fileID) → 直链结果落到 dataDir，
/// 重复汉化同一整合包时不再逐个查 API（PCL 同款元数据缓存思路）。
///
/// 只缓存成功结果；失败不落盘，下一次仍会重试（例如镜像临时 404 恢复后能补上）。
class CfLinkCache {
  CfLinkCache(this.path);

  final String path;
  Map<String, dynamic>? _doc;
  Map<String, dynamic>? _slugs;

  static String key(int projectId, int fileId) => '$projectId:$fileId';

  /// 始终返回「key → 直链 JSON」的 map，并固定放在 [_doc] 里。
  Map<String, dynamic> _load() {
    final doc = _doc;
    if (doc != null) return doc;
    _read();
    return _doc!;
  }

  Map<String, dynamic> _loadSlugs() {
    final slugs = _slugs;
    if (slugs != null) return slugs;
    _read();
    return _slugs!;
  }

  void _read() {
    _doc = <String, dynamic>{};
    _slugs = <String, dynamic>{};
    if (File(path).existsSync()) {
      try {
        final decoded = jsonDecode(File(path).readAsStringSync());
        if (decoded is Map<String, dynamic>) {
          final links = decoded['links'];
          final slugs = decoded['slugs'];
          if (links is Map<String, dynamic>) _doc = links;
          if (slugs is Map<String, dynamic>) _slugs = slugs;
        }
      } catch (_) {}
    }
  }

  void _save() {
    try {
      final f = File(path);
      if (!f.parent.existsSync()) f.parent.createSync(recursive: true);
      f.writeAsStringSync(
        jsonEncode({'links': _load(), 'slugs': _loadSlugs()}),
      );
    } catch (_) {}
  }

  /// 读缓存；返回 null 表示未命中（或条目损坏）。
  CfModLink? get(int projectId, int fileId) {
    final v = _load()[key(projectId, fileId)];
    if (v is! Map<String, dynamic>) return null;
    try {
      return CfModLink.fromJson(v);
    } catch (_) {
      return null;
    }
  }

  /// 写入成功结果并立即持久化；写盘失败不影响主流程。
  void put(int projectId, int fileId, CfModLink link) {
    _load()[key(projectId, fileId)] = link.toJson();
    _save();
  }

  /// 项目 slug 缓存：用于拼可点击的 CurseForge 文件页链接。
  String? getSlug(int projectId) {
    final v = _loadSlugs()['$projectId'];
    return v is String && v.isNotEmpty ? v : null;
  }

  void putSlug(int projectId, String slug) {
    _loadSlugs()['$projectId'] = slug;
    _save();
  }

  /// 已解析过的 `projectId:fileId → 文件名` 映射。
  ///
  /// CF 清单只有数字 ID，本地判断「这个 Mod 是不是已经在包内」必须靠文件名。
  /// 解析过直链的条目已经带着真实文件名，把它交给分析逻辑就能在下次刷新时
  /// 直接认出「已有」，不必再联网核对一遍。
  Map<String, String> knownFileNames() {
    final out = <String, String>{};
    for (final entry in _load().entries) {
      final v = entry.value;
      if (v is! Map) continue;
      final name = '${v['fileName'] ?? ''}'.trim();
      if (name.isEmpty) continue;
      out[entry.key] = name;
    }
    return out;
  }
}

/// 从 CF API 响应里提取直链；downloadUrl 为空时用 fileID 拼 CDN（PCL 同款兜底）。
CfModLink? _cfLinkFromJson(Object? decoded, int projectId, int fileId) {
  if (decoded is! Map) return null;
  final j = decoded['data'];
  if (j is! Map) return null;
  var url = j['downloadUrl'];
  final fileName = '${j['fileName'] ?? 'mod-$projectId-$fileId.jar'}';
  if (url is! String || url.isEmpty) {
    final fid = '$fileId';
    if (fid.length <= 4) return null;
    url = 'https://edge.forgecdn.net/files/'
        '${fid.substring(0, 4)}/${fid.substring(4)}/'
        '${Uri.encodeComponent(fileName)}';
  }
  return CfModLink(
    fileName: fileName,
    url: url,
    size: (j['fileLength'] as num?)?.toInt() ?? 0,
  );
}

String? _slugFromJson(Object? decoded) {
  if (decoded is! Map) return null;
  final j = decoded['data'];
  if (j is! Map) return null;
  final slug = '${j['slug'] ?? ''}'.trim();
  return slug.isEmpty ? null : slug;
}

/// 联网解析单个 CurseForge (projectID,fileID) 的直链。
///
/// 先走 MCIM 公益镜像；镜像没同步到新文件（404）时，若提供了 [apiKey]
/// 则回退官方 api.curseforge.com 重试。API 拿不到 downloadUrl 时用 fileID
/// 手拼 CDN 地址。返回 null 表示解析失败，调用方应计入失败清单而非静默跳过。
Future<CfModLink?> resolveCfModLink(
  int projectId,
  int fileId, {
  bool Function()? cancel,
  CfLinkCache? cache,
  String apiKey = '',

  /// 解析失败时回传人类可读的原因（镜像/官方各自的状态码、限流、无下载地址），
  /// 供补下清单直接展示，避免用户只看到「失败」却不知道该等一等还是手动下载。
  void Function(String reason)? onFail,
}) async {
  if (cancel?.call() ?? false) return null;
  // 缓存命中直接返回，省掉一次 API 往返。
  final cached = cache?.get(projectId, fileId);
  if (cached != null) return cached;
  final client = newHttpClient();
  final reasons = <String>[];
  try {
    final mirrorUri = Uri.parse('$_cfApi/mods/$projectId/files/$fileId');
    final mirrorHeaders = const {'User-Agent': 'MCWorkshop/1.6'};
    var r = await client
        .get(mirrorUri, headers: mirrorHeaders)
        .timeout(const Duration(seconds: 30));
    // 镜像按 IP 限流：换 Key 对它无效，先短暂等一次再问镜像，比立刻
    // 转去烧官方 Key 的配额划算（一批几百个文件时这点很关键）。
    if (r.statusCode == 429) {
      final wait = int.tryParse(r.headers['retry-after'] ?? '') ?? 0;
      final pause = wait > 0 && wait <= 3 ? wait : 1;
      await Future<void>.delayed(Duration(seconds: pause));
      if (cancel?.call() ?? false) return null;
      r = await client
          .get(mirrorUri, headers: mirrorHeaders)
          .timeout(const Duration(seconds: 30));
    }
    if (r.statusCode == 200) {
      final link = _cfLinkFromJson(
        jsonDecode(utf8.decode(r.bodyBytes)),
        projectId,
        fileId,
      );
      if (link != null) {
        cache?.put(projectId, fileId, link);
        return link;
      }
      reasons.add('镜像无下载地址');
    } else {
      reasons.add('镜像 HTTP ${r.statusCode}');
    }

    // 公益镜像 404/数据缺失：回退官方 API，Key 池轮换。
    //
    // CF 的限流按 Key 计，所以 429 的正确反应是**换下一枚 Key**，而不是
    // 守着同一枚等冷却——一个整合包几百个 Mod，等一分钟只够跑几十个。
    // 池内全部限流时才按 Retry-After 等一次；全部失效则直接给手动链接。
    final explicitKey = apiKey.trim();
    final pool = cfApiKeyPool;
    var waited = false;
    var tried = 0;
    final triedKeys = <String>{};
    while (tried < 32) {
      final key = explicitKey.isNotEmpty ? explicitKey : pool.current();
      if (key == null || key.isEmpty) break;
      if (explicitKey.isEmpty) {
        if (triedKeys.contains(key) && pool.allThrottled) break;
        triedKeys.add(key);
        await pool.throttle();
      }
      tried++;
      final official = await client
          .get(
        Uri.parse('$_cfOfficialApi/mods/$projectId/files/$fileId'),
        headers: {
          'User-Agent': 'MCWorkshop/1.6',
          'x-api-key': key,
        },
      )
          .timeout(const Duration(seconds: 30));
      if (official.statusCode == 200) {
        final link = _cfLinkFromJson(
          jsonDecode(utf8.decode(official.bodyBytes)),
          projectId,
          fileId,
        );
        if (link != null) {
          cache?.put(projectId, fileId, link);
          return link;
        }
        reasons.add('官方无下载地址（作者可能禁用第三方下载）');
        break;
      }
      final code = official.statusCode;
      if (code == 429) {
        final wait = int.tryParse(official.headers['retry-after'] ?? '') ?? 0;
        if (explicitKey.isEmpty) {
          pool.markThrottled(key);
          // 池里还有没被限流的 Key 就立刻换，不浪费这批下载的时间。
          if (!pool.allThrottled) continue;
        }
        // 单 Key 或全池限流：按 Retry-After 退避一次再试。
        if (!waited && wait > 0 && wait <= 8) {
          waited = true;
          await Future<void>.delayed(Duration(seconds: wait));
          continue;
        }
        reasons.add(explicitKey.isEmpty && pool.total > 1
            ? '官方 HTTP 429（${pool.total} 枚 Key 均限流，稍后重跑）'
            : '官方 HTTP 429（Key 限流）');
        break;
      }
      if (code == 401 || code == 403) {
        if (explicitKey.isEmpty) {
          pool.markInvalid(key);
          if (pool.hasUsable) continue;
          reasons.add('官方 HTTP $code（已配置的 ${pool.total} 枚 Key 均失效）');
          break;
        }
        reasons.add('官方 HTTP $code（Key 无效）');
        break;
      }
      reasons.add('官方 HTTP $code');
      break;
    }
    if (reasons.isEmpty) reasons.add('没有可用的 CurseForge API Key');
    onFail?.call(reasons.join(' · '));
    return null;
  } catch (e) {
    reasons.add('请求异常：$e');
    onFail?.call(reasons.join(' · '));
    return null;
  } finally {
    client.close();
    cancel?.call();
  }
}

/// 取项目 slug，用于拼「可直接打开」的 CurseForge 手动下载页链接。
/// 镜像元数据通常就能拿到；失败时按 Key 池顺序试官方 API。
///
/// slug 只影响失败清单里链接是否可点，不值得为它死磕：同一个 Key 撞 429
/// 立刻换下一枚，整池都不可用就放弃（链接退化为搜索页，仍然可点）。
Future<String?> resolveCfSlug(
  int projectId, {
  String apiKey = '',
  CfLinkCache? cache,
}) async {
  final cached = cache?.getSlug(projectId);
  if (cached != null) return cached;
  final client = newHttpClient();
  final explicitKey = apiKey.trim();
  final pool = cfApiKeyPool;
  try {
    final mirror = await client
        .get(
          Uri.parse('$_cfApi/mods/$projectId'),
          headers: const {'User-Agent': 'MCWorkshop/1.6'},
        )
        .timeout(const Duration(seconds: 20));
    if (mirror.statusCode == 200) {
      final slug = _slugFromJson(jsonDecode(utf8.decode(mirror.bodyBytes)));
      if (slug != null) {
        cache?.putSlug(projectId, slug);
        return slug;
      }
    }
    var tried = 0;
    while (tried < 8) {
      final key = explicitKey.isNotEmpty ? explicitKey : pool.current();
      if (key == null || key.isEmpty) break;
      if (explicitKey.isEmpty && pool.allThrottled) break;
      tried++;
      final r = await client
          .get(
            Uri.parse('$_cfOfficialApi/mods/$projectId'),
            headers: {'User-Agent': 'MCWorkshop/1.6', 'x-api-key': key},
          )
          .timeout(const Duration(seconds: 20));
      if (r.statusCode == 200) {
        final slug = _slugFromJson(jsonDecode(utf8.decode(r.bodyBytes)));
        if (slug != null) {
          cache?.putSlug(projectId, slug);
          return slug;
        }
        break;
      }
      if (r.statusCode == 429) {
        if (explicitKey.isNotEmpty) break;
        pool.markThrottled(key);
        continue;
      }
      if (r.statusCode == 401 || r.statusCode == 403) {
        if (explicitKey.isNotEmpty) break;
        pool.markInvalid(key);
        continue;
      }
      break;
    }
  } catch (_) {
  } finally {
    client.close();
  }
  return null;
}
