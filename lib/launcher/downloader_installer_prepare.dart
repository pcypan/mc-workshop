part of 'downloader.dart';

/// 把 Maven 坐标（`group:artifact:version[:classifier][@ext]`）转成仓库内相对路径。
///
/// `net.minecraft:client:1.20.1-20230612.114412:mappings@txt`
/// → `net/minecraft/client/1.20.1-20230612.114412/client-1.20.1-20230612.114412-mappings.txt`
String mavenRelativePath(String coord) {
  var s = coord.trim();
  if (s.isEmpty) return '';
  if (s.startsWith('[') && s.endsWith(']')) {
    s = s.substring(1, s.length - 1);
  }
  var ext = 'jar';
  final at = s.indexOf('@');
  if (at >= 0) {
    ext = s.substring(at + 1);
    s = s.substring(0, at);
  }
  final parts = s.split(':');
  if (parts.length < 3) return '';
  final group = parts[0];
  final artifact = parts[1];
  final version = parts[2];
  final classifier = parts.length > 3 ? parts[3] : '';
  final fileName = classifier.isEmpty
      ? '$artifact-$version.$ext'
      : '$artifact-$version-$classifier.$ext';
  return '${group.replaceAll('.', '/')}/$artifact/$version/$fileName';
}

/// 从 `install_profile.json` 取出某一侧的 MOJMAPS 坐标。
String? mojmapsCoordFromProfile(Map<String, dynamic> profile, String side) {
  final data = profile['data'];
  if (data is! Map) return null;
  final mojmaps = data['MOJMAPS'];
  if (mojmaps is! Map) return null;
  final raw = mojmaps[side];
  if (raw is! String) return null;
  var s = raw.trim();
  if (s.startsWith('[') && s.endsWith(']')) {
    s = s.substring(1, s.length - 1);
  }
  return s.isEmpty ? null : s;
}

/// 预先备好 installer 要用的 Mojang mappings，并让它跳过这一步下载。
///
/// 这是整条 Forge 安装链里唯一既不做长度校验、也不重试的下载：
/// installertools 的 `DownloadMojmaps` 直接
/// `Files.copy(url.openStream(), output, REPLACE_EXISTING)` 落盘，连接被中途
/// 切断时只会留下半截文件，随后 `MERGE_MAPPING` 解析崩溃，报
/// `ArrayIndexOutOfBoundsException: Index 3 out of bounds for length 2` —— 与
/// Java、与整合包本身都无关。国内网络下 8 MB 的 client mappings 很容易断。
///
/// 处理：按清单里的 sha1 自己下稳（镜像 + 校验 + 重试，走 [fetchFile]），
/// 落到位后再给该 processor 追加官方支持的 `--skipIfExists`
/// （`DownloadMojmaps` 见到输出文件存在就直接返回），installer 不会再下第二次。
///
/// 返回 false 表示没能准备好 —— 此时**不打补丁**，让 installer 走它自己的
/// 下载路径，行为与改动前一致。
Future<bool> prepareInstallerMojmaps(
  String jarPath,
  String mcDir,
  String mcVersion, {
  required DownloadSource source,
  String side = 'client',
  String cacheDir = '',
  void Function(int done, int total)? onBytes,
  bool Function()? cancel,
  Future<void> Function()? gate,
  DownloadCoordinator? coordinator,
}) async {
  final sep = Platform.pathSeparator;
  final Archive archive;
  final Map<String, dynamic> profile;
  try {
    archive = ZipDecoder().decodeBytes(File(jarPath).readAsBytesSync());
    ArchiveFile? entry;
    for (final f in archive.files) {
      if (f.name == 'install_profile.json') {
        entry = f;
        break;
      }
    }
    if (entry == null) return false;
    final decoded = jsonDecode(utf8.decode(entry.content));
    if (decoded is! Map) return false;
    profile = Map<String, dynamic>.from(decoded);
  } catch (_) {
    return false;
  }

  final coord = mojmapsCoordFromProfile(profile, side);
  if (coord == null) return false;
  final rel = mavenRelativePath(coord);
  if (rel.isEmpty) return false;
  final target =
      '$mcDir${sep}libraries$sep${rel.replaceAll('/', sep)}';
  // 官方清单给出权威的 url / sha1 / size。
  String url = '';
  String wantSha1 = '';
  var wantSize = 0;
  try {
    String? versionUrl;
    for (final v in await fetchVersionManifest(source, cancel: cancel)) {
      if (v.id == mcVersion) {
        versionUrl = v.url;
        break;
      }
    }
    if (versionUrl == null) return false;
    final vj = await _getJsonWithFallback(source, versionUrl, cancel: cancel);
    final downloads = vj['downloads'];
    if (downloads is Map) {
      final m = downloads['${side}_mappings'];
      if (m is Map) {
        url = '${m['url'] ?? ''}';
        wantSha1 = '${m['sha1'] ?? ''}';
        final s = m['size'];
        if (s is int) wantSize = s;
      }
    }
  } catch (_) {
    return false;
  }
  if (url.isEmpty || wantSha1.isEmpty) return false;

  bool intact(String p) {
    final f = File(p);
    if (!f.existsSync()) return false;
    try {
      if (wantSize > 0 && f.lengthSync() != wantSize) return false;
      return sha1.convert(f.readAsBytesSync()).toString() == wantSha1;
    } catch (_) {
      return false;
    }
  }

  final cache = cacheDir.isNotEmpty
      ? cacheDir
      : '$mcDir${sep}launcher_cache';
  final cachePath =
      '$cache$sep${coord.replaceAll(':', '_').replaceAll('@', '_')}';
  if (!intact(cachePath)) {
    try {
      await fetchFile(
        source,
        url,
        cachePath,
        expectSize: wantSize,
        hash: wantSha1,
        onBytes: onBytes,
        cancel: cancel,
        gate: gate,
        coordinator: coordinator,
      );
    } catch (_) {
      return false;
    }
  }
  if (!intact(cachePath)) return false;

  if (!intact(target)) {
    try {
      final tf = File(target);
      tf.parent.createSync(recursive: true);
      File(cachePath).copySync(target);
    } catch (_) {
      return false;
    }
    if (!intact(target)) return false;
  }

  // 注意：**绝不能重写 installer jar 去追加 --skipIfExists**。
  // Forge installer 是签名 jar（META-INF/FORGE.SF + FORGE.RSA），改写
  // install_profile.json 后签名校验失败，JVM 直接拒绝执行，只打印一句
  // "A problem installing was detected, install cannot continue" —— 实测
  // 原始 jar 一次装成功，打过补丁的同一个 jar 必失败。
  // mappings 已经按 sha1 放到 installer 自己要的仓库路径，DownloadMojmaps
  // 命中本地文件即可，不需要任何命令行补丁。
  return true;
}

/// 检测缓存里的 installer 是否被旧版本打过 `--skipIfExists` 补丁。
///
/// 1.7.19 曾改写 install_profile.json 想跳过 mappings 下载，但 Forge
/// installer 是签名 jar（META-INF/FORGE.SF + FORGE.RSA），改写后 JVM 签名
/// 校验失败，只输出 "A problem installing was detected"。这类 jar 必须
/// 重新下载，否则新版本怎么修都还是会复用坏缓存。
///
/// 读不到 / 不是 zip 时返回 false，交给后续正常安装流程报错，不在这里阻断。
bool installerJarWasPatched(String path) {
  final f = File(path);
  if (!f.existsSync()) return false;
  try {
    final archive = ZipDecoder().decodeBytes(f.readAsBytesSync());
    ArchiveFile? entry;
    for (final e in archive.files) {
      if (e.name == 'install_profile.json') {
        entry = e;
        break;
      }
    }
    if (entry == null) return false;
    final decoded = jsonDecode(utf8.decode(entry.content));
    if (decoded is! Map) return false;
    final processors = decoded['processors'];
    if (processors is! List) return false;
    for (final p in processors) {
      if (p is! Map) continue;
      final args = p['args'];
      if (args is List && args.contains('--skipIfExists')) return true;
    }
    return false;
  } catch (_) {
    return false;
  }
}

/// Forge/NeoForge 安装准备完成后的产物。
class PreparedForgeInstaller {
  final String javaPath;
  final String jarPath;
  final String fileId;
  final bool neoForge;

  const PreparedForgeInstaller({
    required this.javaPath,
    required this.jarPath,
    required this.fileId,
    required this.neoForge,
  });
}

/// Forge / NeoForge 安装的「准备」阶段：探测 Java、下载 installer、预置
/// Mojang mappings，并提前把 install_profile 声明的支持库下载到 libraries。
///
/// 拆出来是为了让整合包安装能把这一步和原版 / Mod 下载并行；
/// 也避免官方 installer 运行时自己去 maven 拉库（无进度、慢源下等同卡死）。
Future<PreparedForgeInstaller> prepareForgeInstaller(
  String mcDir, {
  required String mcVersion,
  required String loaderVersion,
  required String javaPath,
  required bool neoForge,
  DownloadSource source = const DownloadSource(),
  void Function(DownloadTaskProgress)? onProgress,
  bool Function()? cancel,
  Future<void> Function()? gate,
  /// 同路径下载协调器：整合包并行安装时与 installVanilla 共用一个实例。
  DownloadCoordinator? coordinator,
}) async {
  final sep = Platform.pathSeparator;
  final cacheDir = '$mcDir${sep}launcher_cache';
  Directory(cacheDir).createSync(recursive: true);

  // 先确认有能跑 installer 的 Java 再下载：装包时 Java 往往还没在设置里
  // 指定（用户只是直接点了安装），下完 20 MB 安装器才发现没有 Java，
  // 屏幕上是「安装包 100% → 失败」，很容易误读成下载失败。
  final installerJava = await resolveInstallerJava(mcDir, mcVersion, javaPath);
  if (!installerJava.ok) {
    throw Exception(
      '安装${neoForge ? ' NeoForge' : ' Forge'} 需要 Java ${installerJava.need}，'
      '本机没探测到可用的运行时'
      '${installerJava.found.isEmpty ? '' : '（只找到 ${installerJava.found.join('、')}）'}。'
      '请到「游戏启动 → 设置 → Java」指定 java.exe 后重试。',
    );
  }

  final info = forgeInstallerInfo(
    mcVersion: mcVersion,
    loaderVersion: loaderVersion,
    neoForge: neoForge,
  );
  final jarPath = '$cacheDir$sep${info.jarName}';
  // 1.7.19 打过补丁的 jar 签名已经坏了，留在缓存里会被 fetchFile 直接复用，
  // 必须先删掉强制重下，否则本次修复等于没做。
  if (installerJarWasPatched(jarPath)) {
    try {
      File(jarPath).deleteSync();
    } catch (_) {
      // 删不掉时后面下载会覆盖或报错，由 fetchFile 给出明确原因。
    }
  }
  onProgress?.call(
    DownloadTaskProgress(
      '安装包',
      0,
      1,
      '下载 ${neoForge ? 'NeoForge' : 'Forge'} ${info.fileId}（镜像优先）',
    ),
  );
  await fetchFile(
    source,
    info.url,
    jarPath,
    cancel: cancel,
    gate: gate,
    coordinator: coordinator,
    onBytes: (done, total) {
      onProgress?.call(
        DownloadTaskProgress(
          '安装包',
          done,
          total > 0 ? total : 0,
          total > 0
              ? '${(done / 1024 / 1024).toStringAsFixed(1)} / '
                  '${(total / 1024 / 1024).toStringAsFixed(1)} MB'
              : '已下载 ${(done / 1024).round()} KB',
        ),
      );
    },
  );
  onProgress?.call(const DownloadTaskProgress('安装包', 1, 1, '安装包就绪'));

  // installer 下载 Mojang mappings 时不做长度校验（详见 prepareInstallerMojmaps
  // 的注释），先自己按 sha1 备好并让它跳过这一步，避免半截文件把整条
  // processor 链带崩。失败不阻断：退回 installer 自己的下载行为。
  await prepareInstallerMojmaps(
    jarPath,
    mcDir,
    mcVersion,
    source: source,
    cacheDir: cacheDir,
    cancel: cancel,
    gate: gate,
    coordinator: coordinator,
    onBytes: (done, total) {
      onProgress?.call(
        DownloadTaskProgress(
          '安装',
          done,
          total > 0 ? total : 0,
          total > 0
              ? '下载映射文件 ${(done / 1024 / 1024).toStringAsFixed(1)} / '
                  '${(total / 1024 / 1024).toStringAsFixed(1)} MB'
              : '下载映射文件 ${(done / 1024).round()} KB',
        ),
      );
    },
  );

  // 预下 Forge 支持库：installer 缺少这些库时会自己慢速拉取且无进度输出。
  await prefetchForgeProfileLibraries(
    jarPath,
    mcDir,
    source: source,
    onProgress: onProgress,
    cancel: cancel,
    gate: gate,
    coordinator: coordinator,
  );

  return PreparedForgeInstaller(
    javaPath: installerJava.path,
    jarPath: jarPath,
    fileId: info.fileId,
    neoForge: neoForge,
  );
}
