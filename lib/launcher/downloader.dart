/// 下载与安装：原版、Fabric/Quilt、Forge/NeoForge、资源补全。
///
/// 国内网络优先走 BMCLAPI 镜像（Mojang 官方域在国内经常龟速/超时），
/// 镜像失败自动回退官方地址；所有下载都支持取消与进度回调。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

import 'net_engine.dart';
import 'version_meta.dart';

/// 下载阶段（UI 直接显示 label）。
class DownloadTaskProgress {
  final String stage;
  final int done;
  final int total;
  final String message;
  const DownloadTaskProgress(this.stage, this.done, this.total, this.message);

  double get ratio => total <= 0 ? 0 : (done / total).clamp(0.0, 1.0);
}

class DownloadCancelledError implements Exception {
  const DownloadCancelledError();
  @override
  String toString() => '已取消';
}

/// 镜像开关：true = BMCLAPI（默认，国内快），false = 官方。
class DownloadSource {
  final bool useMirror;
  const DownloadSource({this.useMirror = true});

  static const _map = <String, String>{
    'https://piston-meta.mojang.com': 'https://bmclapi2.bangbang93.com',
    'https://launchermeta.mojang.com': 'https://bmclapi2.bangbang93.com',
    'https://launcher.mojang.com': 'https://bmclapi2.bangbang93.com',
    'https://piston-data.mojang.com': 'https://bmclapi2.bangbang93.com',
    'https://libraries.minecraft.net': 'https://bmclapi2.bangbang93.com/maven',
    'https://resources.download.minecraft.net':
        'https://bmclapi2.bangbang93.com/assets',
    'https://maven.minecraftforge.net': 'https://bmclapi2.bangbang93.com/maven',
    'https://files.minecraftforge.net/maven':
        'https://bmclapi2.bangbang93.com/maven',
    'https://maven.neoforged.net/releases':
        'https://bmclapi2.bangbang93.com/maven',
    'https://maven.fabricmc.net': 'https://bmclapi2.bangbang93.com/maven',
  };

  String rewrite(String url) {
    if (!useMirror) return url;
    for (final e in _map.entries) {
      if (url.startsWith(e.key)) {
        return url.replaceFirst(e.key, e.value);
      }
    }
    return url;
  }
}

/// 版本清单里的一条。
class RemoteVersion {
  final String id;
  final String type;
  final String url;
  final DateTime? releaseTime;
  const RemoteVersion(this.id, this.type, this.url, this.releaseTime);

  bool get isRelease => type == 'release';
}

const _ua = {'User-Agent': 'MCModLocalizer/4.0 (launcher module)'};

Future<Map<String, dynamic>> _getJson(
  String url, {
  int timeout = 30,
  bool Function()? cancel,
}) async {
  if (cancel?.call() == true) throw const DownloadCancelledError();
  final resp = await http
      .get(Uri.parse(url), headers: _ua)
      .timeout(Duration(seconds: timeout));
  if (resp.statusCode != 200) {
    throw Exception('HTTP ${resp.statusCode}：$url');
  }
  return Map<String, dynamic>.from(
    jsonDecode(utf8.decode(resp.bodyBytes)) as Map,
  );
}

/// 拉取全部可用版本（含快照），镜像优先。
Future<List<RemoteVersion>> fetchVersionManifest(
  DownloadSource source, {
  bool Function()? cancel,
}) async {
  const official =
      'https://piston-meta.mojang.com/mc/game/version_manifest_v2.json';
  Map<String, dynamic> j;
  try {
    j = await _getJson(source.rewrite(official), cancel: cancel);
  } catch (_) {
    j = await _getJson(official, cancel: cancel);
  }
  final list = j['versions'];
  if (list is! List) return const [];
  final out = <RemoteVersion>[];
  for (final e in list) {
    if (e is! Map) continue;
    out.add(
      RemoteVersion(
        '${e['id'] ?? ''}',
        '${e['type'] ?? 'release'}',
        '${e['url'] ?? ''}',
        DateTime.tryParse('${e['releaseTime'] ?? ''}'),
      ),
    );
  }
  return out;
}

/// 按 PCL 的 DlSource* 规则把一个官方 URL 展开成候选源。
///
/// 关掉镜像时只保留原址；Mod 平台 CDN、Adoptium 等不走 MC 镜像。
List<String> _sourceUrls(DownloadSource source, String url) {
  if (!source.useMirror) return [url];
  if (url.startsWith('https://resources.download.minecraft.net') ||
      url.startsWith('http://resources.download.minecraft.net') ||
      url.startsWith('https://piston-data.mojang.com/') &&
          url.contains('/assets/')) {
    return DlSources.resource(url);
  }
  if (url.contains('libraries.minecraft.net') ||
      url.contains('maven.minecraftforge.net') ||
      url.contains('maven.neoforged.net') ||
      url.contains('maven.fabricmc.net') ||
      url.contains('maven.quiltmc.org') ||
      url.contains('files.minecraftforge.net') ||
      url.contains('bmclapi2.bangbang93.com/maven')) {
    return DlSources.library(url);
  }
  if (url.contains('piston-meta.mojang.com') ||
      url.contains('piston-data.mojang.com') ||
      url.contains('launchermeta.mojang.com') ||
      url.contains('launcher.mojang.com')) {
    return DlSources.launcherOrMeta(url);
  }
  return DlSources.mod(url);
}

/// 单个文件下载：PCL 引擎（多源回退 + 断点续传 + 分块 + SHA1/MD5 校验）。
/// [expectSize] 与 [hash] 来自版本清单，缺失时退化为最小尺寸检查。
Future<void> fetchFile(
  DownloadSource source,
  String url,
  String outPath, {
  void Function(int done, int total)? onBytes,
  bool Function()? cancel,
  int expectSize = 0,
  String? hash,
}) async {
  final file = NetFile(
    _sourceUrls(source, url),
    outPath,
    checker: FileChecker(
      minSize: expectSize > 0 ? expectSize : 1,
      actualSize: expectSize,
      hash: hash,
    ),
  );
  await file.download(
    onProgress: (p) => onBytes?.call(p.done, p.total),
    cancel: cancel,
  );
}

/// 并发池：固定并发跑完所有任务，任一失败不中断其余（返回失败列表）。
Future<List<String>> runPool<T>(
  List<T> items,
  Future<void> Function(T item) worker, {
  int concurrency = 8,
  bool Function()? cancel,
}) async {
  final errors = <String>[];
  var next = 0;
  Future<void> lane() async {
    while (true) {
      if (cancel?.call() == true) return;
      final i = next++;
      if (i >= items.length) return;
      try {
        await worker(items[i]);
      } catch (e) {
        errors.add('$e');
      }
    }
  }

  final lanes = <Future<void>>[];
  for (var i = 0; i < concurrency && i < items.length; i++) {
    lanes.add(lane());
  }
  await Future.wait(lanes);
  return errors;
}

/// 安装原版：[onProgress] 覆盖 json / client.jar / 库 / 资源四个阶段。
Future<void> installVanilla(
  String mcDir,
  RemoteVersion version,
  DownloadSource source, {
  void Function(DownloadTaskProgress)? onProgress,
  bool Function()? cancel,
  bool includeAssets = true,
}) async {
  final sep = Platform.pathSeparator;
  void report(String stage, int done, int total, String msg) =>
      onProgress?.call(DownloadTaskProgress(stage, done, total, msg));

  report('版本描述', 0, 1, '获取 ${version.id} 的 version json');
  var metaJson = await _getJson(source.rewrite(version.url), cancel: cancel);
  final versionDir = '$mcDir${sep}versions$sep${version.id}';
  Directory(versionDir).createSync(recursive: true);
  final jsonPath = '$versionDir$sep${version.id}.json';
  File(jsonPath).writeAsStringSync(
    const JsonEncoder.withIndent('  ').convert(metaJson),
  );
  report('版本描述', 1, 1, '已保存 ${version.id}.json');

  final meta = VersionMeta.fromJson(metaJson, fallbackId: version.id);
  final libDir = '$mcDir${sep}libraries';

  // ---- client.jar ----
  final downloads = metaJson['downloads'];
  String? clientUrl;
  String? clientHash;
  int clientSize = 0;
  if (downloads is Map && downloads['client'] is Map) {
    final c = Map<String, dynamic>.from(downloads['client'] as Map);
    clientUrl = c['url'] as String?;
    clientSize = (c['size'] as num?)?.toInt() ?? 0;
    clientHash = c['sha1'] as String?;
  }
  if (clientUrl != null) {
    report('客户端', 0, 1, '下载 ${version.id}.jar');
    await fetchFile(
      source,
      clientUrl,
      '$versionDir$sep${version.id}.jar',
      expectSize: clientSize,
      hash: clientHash,
      cancel: cancel,
      onBytes: (d, t) => report('客户端', d, t, '下载 ${version.id}.jar'),
    );
    report('客户端', 1, 1, '客户端就绪');
  }

  // ---- libraries（只下当前平台规则通过的）----
  final libs = meta.libraries
      .where((l) => l.allows(OsContext.windows, const {}))
      .where((l) => !l.isNativeArchive)
      .toList();
  var libDone = 0;
  final libErrors = await runPool(
    libs,
    (lib) async {
      final rel = lib.relativePath;
      final url = lib.downloadUrl;
      if (rel == null || url == null) return;
      final out = '$libDir$sep${rel.replaceAll('/', sep)}';
      if (File(out).existsSync()) {
        libDone++;
        return;
      }
      await fetchFile(source, url, out, cancel: cancel);
      libDone++;
      report('依赖库', libDone, libs.length, '已下载 $libDone/${libs.length}');
    },
    concurrency: 8,
    cancel: cancel,
  );
  if (libErrors.isNotEmpty) {
    report('依赖库', libDone, libs.length, '${libErrors.length} 个库下载失败');
  } else {
    report('依赖库', libs.length, libs.length, '依赖库就绪（${libs.length} 个）');
  }

  if (!includeAssets) return;

  // ---- 资源索引 ----
  final assetIndexRaw = metaJson['assetIndex'];
  if (assetIndexRaw is! Map) return;
  final ai = Map<String, dynamic>.from(assetIndexRaw);
  final aiId = '${ai['id'] ?? ''}';
  final aiUrl = ai['url'] as String?;
  if (aiId.isEmpty || aiUrl == null) return;
  final aiPath = '$mcDir${sep}assets${sep}indexes$sep$aiId.json';
  report('资源索引', 0, 1, '下载资源索引 $aiId');
  await fetchFile(
    source,
    aiUrl,
    aiPath,
    expectSize: (ai['size'] as num?)?.toInt() ?? 0,
    hash: ai['sha1'] as String?,
    cancel: cancel,
  );
  report('资源索引', 1, 1, '资源索引就绪');

  // ---- 资源对象（objects）----
  final Map<String, dynamic> index;
  try {
    index = Map<String, dynamic>.from(
      jsonDecode(File(aiPath).readAsStringSync()) as Map,
    );
  } catch (_) {
    return;
  }
  final objects = index['objects'];
  if (objects is! Map) return;
  final entries = <(String, String, int)>[];
  for (final e in objects.entries) {
    final v = e.value;
    if (v is! Map) continue;
    final hash = '${v['hash'] ?? ''}';
    if (hash.length < 2) continue;
    entries.add((hash, '${e.key}', (v['size'] as num?)?.toInt() ?? 0));
  }
  final objectsDir = '$mcDir${sep}assets${sep}objects';
  var done = 0;
  var skipped = 0;
  final errors = await runPool(
    entries,
    (it) async {
      final (hash, _, size) = it;
      final sub = hash.substring(0, 2);
      final out = '$objectsDir$sep$sub$sep$hash';
      if (File(out).existsSync()) {
        final len = File(out).lengthSync();
        if (size <= 0 || len == size) {
          done++;
          skipped++;
          return;
        }
      }
      await fetchFile(
        source,
        'https://resources.download.minecraft.net/$sub/$hash',
        out,
        expectSize: size,
        cancel: cancel,
      );
      done++;
      if (done % 20 == 0) {
        report('资源文件', done, entries.length, '已下载 $done/${entries.length}');
      }
    },
    concurrency: 10,
    cancel: cancel,
  );
  report(
    '资源文件',
    done,
    entries.length,
    '资源就绪：$done/${entries.length}（已有 $skipped）${errors.isEmpty ? '' : '，${errors.length} 个失败'}',
  );
}

/// Fabric / Quilt 安装：拉 meta 的 profile json，落成独立版本的 version json。
/// 原版父版本必须已安装（json 里有 inheritsFrom）。
Future<String> installFabricLike(
  String mcDir, {
  required String mcVersion,
  required bool quilt,
  String loaderVersion = '',
  DownloadSource source = const DownloadSource(),
  void Function(DownloadTaskProgress)? onProgress,
  bool Function()? cancel,
}) async {
  final sep = Platform.pathSeparator;
  final metaBase = quilt
      ? 'https://meta.quiltmc.org/v3'
      : 'https://meta.fabricmc.net/v2';

  onProgress?.call(
    const DownloadTaskProgress('加载器', 0, 2, '查询可用加载器版本'),
  );
  var loader = loaderVersion;
  if (loader.isEmpty) {
    final list = await http
        .get(Uri.parse('$metaBase/versions/loader/$mcVersion'), headers: _ua)
        .timeout(const Duration(seconds: 20));
    if (list.statusCode != 200) {
      throw Exception('没有找到 $mcVersion 的${quilt ? 'Quilt' : 'Fabric'}加载器');
    }
    final arr = jsonDecode(utf8.decode(list.bodyBytes));
    if (arr is! List || arr.isEmpty) {
      throw Exception('$mcVersion 没有可用的${quilt ? 'Quilt' : 'Fabric'}加载器');
    }
    final first = arr.first;
    loader = first is Map
        ? '${(first['loader'] is Map ? first['loader']['version'] : null) ?? ''}'
        : '';
    if (loader.isEmpty) throw Exception('加载器版本解析失败');
  }
  onProgress?.call(
    DownloadTaskProgress('加载器', 1, 2, '加载器 $loader，获取 profile'),
  );

  final profileUrl =
      '$metaBase/versions/loader/$mcVersion/$loader/profile/json';
  final profile = await _getJson(profileUrl, cancel: cancel);
  final id = '${profile['id'] ?? '${quilt ? 'quilt' : 'fabric'}-loader-$loader-$mcVersion'}';
  final dir = '$mcDir${sep}versions$sep$id';
  Directory(dir).createSync(recursive: true);
  File('$dir$sep$id.json').writeAsStringSync(
    const JsonEncoder.withIndent('  ').convert(profile),
  );
  onProgress?.call(DownloadTaskProgress('加载器', 2, 2, '已安装 $id'));

  // profile 里的库没有 downloads 字段，这里按 maven 坐标补下载。
  final meta = VersionMeta.fromJson(profile, fallbackId: id);
  final libsDir = '$mcDir${sep}libraries';
  final libs = meta.libraries
      .where((l) => l.allows(OsContext.windows, const {}))
      .toList();
  var done = 0;
  await runPool(
    libs,
    (lib) async {
      final rel = lib.relativePath;
      if (rel == null) return;
      final out = '$libsDir$sep${rel.replaceAll('/', sep)}';
      if (File(out).existsSync()) {
        done++;
        return;
      }
      final base = quilt
          ? 'https://maven.quiltmc.org/repository/release'
          : 'https://maven.fabricmc.net';
      await fetchFile(source, '$base/$rel', out, cancel: cancel);
      done++;
      onProgress?.call(
        DownloadTaskProgress('加载器库', done, libs.length, '$done/${libs.length}'),
      );
    },
    concurrency: 6,
    cancel: cancel,
  );
  return id;
}

/// Forge / NeoForge 安装：下载官方 installer 并用 Java 跑 `--installClient`。
///
/// 这是最稳的做法 —— 安装器会自己生成合并好的 version json 与依赖，
/// 不必在这里重复实现加载器安装逻辑。
Future<String> installForgeLike(
  String mcDir, {
  required String mcVersion,
  required String loaderVersion,
  required String javaPath,
  required bool neoForge,
  DownloadSource source = const DownloadSource(),
  void Function(DownloadTaskProgress)? onProgress,
  bool Function()? cancel,
}) async {
  final sep = Platform.pathSeparator;
  final cacheDir = '$mcDir${sep}launcher_cache';
  Directory(cacheDir).createSync(recursive: true);

  // NeoForge 版本号形如 21.1.172，需要拼成 21.1.172；Forge 是 <mc>-<ver>。
  final String fileId;
  final String url;
  if (neoForge) {
    fileId = loaderVersion;
    url = 'https://maven.neoforged.net/releases/net/neoforged/neoforge/'
        '$loaderVersion/neoforge-$loaderVersion-installer.jar';
  } else {
    fileId = '$mcVersion-$loaderVersion';
    url = 'https://maven.minecraftforge.net/net/minecraftforge/forge/'
        '$fileId/forge-$fileId-installer.jar';
  }
  final jarPath = '$cacheDir$sep${neoForge ? 'neoforge' : 'forge'}-$fileId-installer.jar';
  onProgress?.call(
    DownloadTaskProgress('安装包', 0, 1, '下载 ${neoForge ? 'NeoForge' : 'Forge'} 安装包'),
  );
  await fetchFile(source, url, jarPath, cancel: cancel);
  onProgress?.call(DownloadTaskProgress('安装包', 1, 1, '安装包就绪'));

  if (javaPath.isEmpty) {
    throw Exception('安装${neoForge ? ' NeoForge' : ' Forge'} 需要 Java，请先在设置里选择');
  }
  onProgress?.call(
    const DownloadTaskProgress('安装', 0, 1, '运行安装器（可能需要 1–3 分钟）'),
  );
  final r = await Process.run(
    javaPath,
    ['-jar', jarPath, '--installClient', mcDir],
    workingDirectory: mcDir,
  );
  final log = '${r.stdout}\n${r.stderr}';
  if (r.exitCode != 0) {
    throw Exception('安装器退出码 ${r.exitCode}：${log.split('\n').take(8).join(' ')}');
  }
  onProgress?.call(const DownloadTaskProgress('安装', 1, 1, '安装器执行完成'));

  // 安装器生成的版本 id 通常是 <mc>-forge-<ver> / neoforge-<ver>
  final versionsDir = Directory('$mcDir${sep}versions');
  String? found;
  if (versionsDir.existsSync()) {
    for (final e in versionsDir.listSync()) {
      if (e is! Directory) continue;
      final name = e.path.split(sep).last.toLowerCase();
      if (neoForge && name.contains('neoforge') && name.contains(mcVersion)) {
        found = e.path.split(sep).last;
      } else if (!neoForge && name.contains('forge') && name.contains(mcVersion)) {
        found = e.path.split(sep).last;
      }
    }
  }
  if (found == null) {
    throw Exception('安装器执行成功，但没有找到新生成的版本目录');
  }
  return found;
}

/// 启动体检认定的缺失文件类型。
enum LaunchFileKind { library, native, clientJar, assetIndex }

/// 一条待补全的启动文件。
class MissingLaunchFile {
  final LaunchFileKind kind;
  final String path; // 本地绝对路径
  String? url; // 首选下载地址；为空表示只能提示用户手动处理（联网兜底时可回填）
  final int size;
  final String? hash;
  final String label;

  MissingLaunchFile({
    required this.kind,
    required this.path,
    required this.url,
    this.size = 0,
    this.hash,
    required this.label,
  });
}

/// 按 Maven 坐标的 group 推断仓库根，和 [DownloadSource] 的镜像映射同域。
String _mavenRepoFor(String group) {
  if (group.startsWith('net.fabricmc')) return 'https://maven.fabricmc.net/';
  if (group.startsWith('org.quiltmc')) {
    return 'https://maven.quiltmc.org/repository/release/';
  }
  if (group.startsWith('net.neoforged')) {
    return 'https://maven.neoforged.net/releases/';
  }
  if (group.startsWith('net.minecraftforge')) {
    return 'https://maven.minecraftforge.net/';
  }
  return 'https://libraries.minecraft.net/';
}

/// 旧式 native 库相对 libraries/ 的路径（json 缺 classifiers.path 时按坐标拼）。
String? _nativeRelativePath(Library lib, String classifier) {
  if (lib.group.isEmpty || lib.artifactName.isEmpty || lib.version.isEmpty) {
    return null;
  }
  return '${lib.group.replaceAll('.', '/')}/${lib.artifactName}/${lib.version}/'
      '${lib.artifactName}-${lib.version}-$classifier.jar';
}

/// 与 buildLaunchPlan 完全对齐地收集磁盘上缺失的启动文件。
///
/// 覆盖四类：普通库 / native 库 / 客户端 jar / 资源索引。
/// 旧版只补普通库，导致「点下载补全后仍显示缺失文件」。
List<MissingLaunchFile> collectMissingLaunchFiles(
  String mcDir,
  String versionId, {
  Map<String, bool> features = const {'has_custom_resolution': true},
}) {
  final sep = Platform.pathSeparator;
  final versionsDir = '$mcDir${sep}versions';
  final libsDir = '$mcDir${sep}libraries';
  final assetsDir = '$mcDir${sep}assets';
  final meta = VersionMeta.load(versionsDir, versionId);
  final out = <MissingLaunchFile>[];
  final seen = <String>{};
  void add(MissingLaunchFile f) {
    if (seen.add(f.path.toLowerCase())) out.add(f);
  }

  for (final lib in meta.libraries) {
    if (!lib.allows(OsContext.windows, features)) continue;
    if (lib.isNativeArchive) {
      final cls = lib.nativeClassifier(OsContext.windows);
      if (cls == null) continue;
      final entry = lib.classifiers?[cls];
      final rel = entry is Map && entry['path'] is String && entry['path']!.isNotEmpty
          ? entry['path'] as String
          : _nativeRelativePath(lib, cls);
      if (rel == null) continue;
      final abs = '$libsDir$sep${rel.replaceAll('/', sep)}';
      if (File(abs).existsSync()) continue;
      final url = entry is Map && entry['url'] is String && entry['url']!.isNotEmpty
          ? entry['url'] as String
          : '${_mavenRepoFor(lib.group)}$rel';
      add(MissingLaunchFile(
        kind: LaunchFileKind.native,
        path: abs,
        url: url,
        size: entry is Map ? (entry['size'] as num?)?.toInt() ?? 0 : 0,
        hash: entry is Map ? entry['sha1'] as String? : null,
        label: rel.split('/').last,
      ));
      continue;
    }
    final rel = lib.relativePath;
    if (rel == null) continue;
    final abs = '$libsDir$sep${rel.replaceAll('/', sep)}';
    if (File(abs).existsSync()) continue;
    // 没有 downloads.url 时按 Maven 坐标拼仓库地址，不再静默跳过。
    final url = lib.downloadUrl ?? '${_mavenRepoFor(lib.group)}$rel';
    add(MissingLaunchFile(
      kind: LaunchFileKind.library,
      path: abs,
      url: url,
      size: (lib.artifact?['size'] as num?)?.toInt() ?? 0,
      hash: lib.artifact?['sha1'] as String?,
      label: rel.split('/').last,
    ));
  }

  // 客户端 jar：与 buildLaunchPlan 共用 resolveJarId，避免检查 A、补全 B。
  final jarId = resolveJarId(mcDir, meta);
  final clientJar = '$versionsDir$sep$jarId$sep$jarId.jar';
  if (!File(clientJar).existsSync()) {
    final d = meta.raw['downloads'];
    Map<String, dynamic>? client;
    if (d is Map && d['client'] is Map) {
      client = Map<String, dynamic>.from(d['client'] as Map);
    }
    add(MissingLaunchFile(
      kind: LaunchFileKind.clientJar,
      path: clientJar,
      url: client?['url'] as String?,
      size: (client?['size'] as num?)?.toInt() ?? 0,
      hash: client?['sha1'] as String?,
      label: '$jarId.jar',
    ));
  }

  // 资源索引：旧版完全没补，是「补全后仍缺」的另一大来源。
  final aiId = resolveAssetIndexId(meta);
  final aiPath = '$assetsDir${sep}indexes$sep$aiId.json';
  if (!File(aiPath).existsSync()) {
    final rawAi = meta.raw['assetIndex'];
    Map<String, dynamic>? ai;
    if (rawAi is Map) ai = Map<String, dynamic>.from(rawAi);
    add(MissingLaunchFile(
      kind: LaunchFileKind.assetIndex,
      path: aiPath,
      url: meta.assetIndexUrl ?? ai?['url'] as String?,
      size: (ai?['size'] as num?)?.toInt() ?? 0,
      hash: ai?['sha1'] as String?,
      label: '$aiId.json',
    ));
  }
  return out;
}

/// 残缺 version json 没给下载地址时，从官方版本清单按 MC 版本反查。
Future<Map<LaunchFileKind, String>> _lookupLaunchFileUrls(
  String mcDir,
  String versionId,
  DownloadSource source, {
  bool Function()? cancel,
}) async {
  final meta = VersionMeta.load('$mcDir${Platform.pathSeparator}versions', versionId);
  final raw = [meta.inheritsFrom, meta.clientVersion, meta.id]
      .whereType<String>()
      .where((s) => s.isNotEmpty);
  final mcVersion = raw.firstWhere(
    (s) => RegExp(r'^\d+\.\d+').hasMatch(s),
    orElse: () => '',
  );
  if (mcVersion.isEmpty) return const {};

  final manifest = await fetchVersionManifest(source, cancel: cancel);
  RemoteVersion? remote;
  for (final v in manifest) {
    if (v.id == mcVersion) {
      remote = v;
      break;
    }
  }
  if (remote == null) return const {};

  final json = await _getJson(source.rewrite(remote.url), cancel: cancel);
  final out = <LaunchFileKind, String>{};
  final d = json['downloads'];
  if (d is Map && d['client'] is Map) {
    final u = d['client']['url'];
    if (u is String && u.isNotEmpty) out[LaunchFileKind.clientJar] = u;
  }
  final ai = json['assetIndex'];
  if (ai is Map) {
    final u = ai['url'];
    if (u is String && u.isNotEmpty) out[LaunchFileKind.assetIndex] = u;
  }
  return out;
}

/// 补全已安装实例缺失的依赖（启动前体检用）。
/// 返回 (补全数, 失败列表)；失败列表含具体文件名，UI 可直接列出。
Future<(int, List<String>)> repairInstance(
  String mcDir,
  String versionId,
  DownloadSource source, {
  void Function(DownloadTaskProgress)? onProgress,
  bool Function()? cancel,
}) async {
  final missing = collectMissingLaunchFiles(mcDir, versionId);
  if (missing.isEmpty) {
    onProgress?.call(const DownloadTaskProgress('补全', 1, 1, '依赖已完整'));
    return (0, const <String>[]);
  }

  // 残缺 version json（PCL 整合包常见）可能既没 downloads 也没 assetIndex，
  // 此时从官方版本清单按 MC 版本查真实下载地址，避免卡在「无法下载」。
  final noUrl = missing.where((f) => f.url == null || f.url!.isEmpty).toList();
  if (noUrl.isNotEmpty) {
    onProgress?.call(
      const DownloadTaskProgress('补全', 0, 1, '查询下载地址…'),
    );
    try {
      final urls = await _lookupLaunchFileUrls(
        mcDir,
        versionId,
        source,
        cancel: cancel,
      );
      for (final f in noUrl) {
        final found = urls[f.kind];
        if (found != null) {
          f.url = found;
        }
      }
    } catch (_) {
      // 联网查不到时保留原错误提示，不影响其余文件补全。
    }
  }

  var done = 0;
  final errors = await runPool(
    missing,
    (f) async {
      if (cancel?.call() == true) throw const DownloadCancelledError();
      if (f.url == null || f.url!.isEmpty) {
        // 没有下载地址必须报错，不能静默跳过——否则 UI 还会提示仍缺文件。
        throw Exception('${f.label} 没有可下载地址，请在游戏中心重装该版本');
      }
      await fetchFile(
        source,
        f.url!,
        f.path,
        expectSize: f.size,
        hash: f.hash,
        cancel: cancel,
      );
      done++;
      onProgress?.call(
        DownloadTaskProgress(
          '补全',
          done,
          missing.length,
          '补全 $done/${missing.length}',
        ),
      );
    },
    concurrency: 6,
    cancel: cancel,
  );
  return (done, errors);
}
