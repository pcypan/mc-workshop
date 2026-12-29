part of 'downloader.dart';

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
  // 与启动计划共用全集：补全宁可多下几个用不到的库，也不能漏掉
  // feature-gated 的库（否则体检说缺、补全清单却不补，用户反复点补全无效）。
  Map<String, bool> features = kLaunchFeaturesForRepair,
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

  for (final lib in meta.librariesFor(OsContext.windows, features)) {
    if (lib.needsNativeExtraction) {
      final cls = lib.nativeClassifier(OsContext.windows);
      if (cls == null) continue;
      final entry = lib.classifiers?[cls];
      final rel = entry is Map && entry['path'] is String && entry['path']!.isNotEmpty
          ? entry['path'] as String
          : _nativeRelativePath(lib, cls);
      if (rel == null || !isSafeRelativeZipPath(rel)) continue;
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
  if (!isSafeRelativeZipPath(jarId)) return out;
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
  if (!isSafeRelativeZipPath(aiId)) return out;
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

  final json = await _getJsonWithFallback(source, remote.url, cancel: cancel);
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

/// 给没有下载地址的缺失文件，从官方版本清单按 MC 版本反查真实地址。
/// 残缺 version json（PCL 整合包常见）既没 downloads 也没 assetIndex 时靠它兜底。
/// 联网查不到时保留原状态，不影响其余文件补全；原地修改 [missing] 的 url。
Future<void> resolveMissingLaunchFileUrls(
  String mcDir,
  String versionId,
  DownloadSource source,
  List<MissingLaunchFile> missing, {
  bool Function()? cancel,
  void Function()? onLookup,
}) async {
  final noUrl = missing.where((f) => f.url == null || f.url!.isEmpty).toList();
  if (noUrl.isEmpty) return;
  onLookup?.call();
  try {
    final urls = await _lookupLaunchFileUrls(
      mcDir,
      versionId,
      source,
      cancel: cancel,
    );
    for (final f in noUrl) {
      final found = urls[f.kind];
      if (found != null) f.url = found;
    }
  } catch (_) {
    // 联网查不到时保留原错误提示，不影响其余文件补全。
  }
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

  await resolveMissingLaunchFileUrls(
    mcDir,
    versionId,
    source,
    missing,
    cancel: cancel,
    onLookup: () => onProgress?.call(
      const DownloadTaskProgress('补全', 0, 1, '查询下载地址…'),
    ),
  );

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
