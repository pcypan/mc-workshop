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

// Key 池的实现独立成文件便于单测；对外仍从本模块取，调用方不必知道拆分。
export 'cf_key_pool.dart'
    show CfKeyPool, kCfKeyCooldown, kCommunityCfApiKeys, parseCfApiKeys;
import 'modpack.dart'
    show
        ModpackInfo,
        ModpackKind,
        decodeZipTolerant,
        mrpackEnvClient,
        parseFullPackVersionText,
        safeModpackTarget;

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
    final hasJar = File(
      '${e.path}${Platform.pathSeparator}$versionId.jar',
    ).existsSync() || File('${e.path}${Platform.pathSeparator}$id.jar').existsSync();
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
  var localCount = 0;
  if (unpackDir.isNotEmpty) {
    localCount = _jarFilesIn(
      Directory('$unpackDir${Platform.pathSeparator}mods'),
    ).length;
  }

  if (info.kind == ModpackKind.mrpack && files is List) {
    for (final f in files.whereType<Map<String, dynamic>>()) {
      final rel = (f['path'] as String? ?? '').replaceAll('\\', '/');
      if (!rel.toLowerCase().endsWith('.jar')) continue;
      // PCL 同款 env 语义：client=unsupported 静默跳过，optional 不自动下载。
      final env = mrpackEnvClient(f);
      if (env == 'unsupported') continue;
      if (unpackDir.isNotEmpty) {
        final out = safeModpackTarget(unpackDir, rel);
        if (out != null && File(out).existsSync()) continue;
      }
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
  }

  return ModpackResourceReport(
    dependencies: deps,
    mods: mods,
    optionalMods: optionalMods,
    declaredModCount: info.modCount,
    localModCount: localCount,
  );
}

List<File> _jarFilesIn(Directory dir) {
  if (!dir.existsSync()) return const [];
  return dir
      .listSync(recursive: true)
      .whereType<File>()
      .where((f) => f.path.toLowerCase().endsWith('.jar'))
      .toList();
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
