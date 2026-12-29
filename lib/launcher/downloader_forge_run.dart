part of 'downloader.dart';

/// 执行 Forge/NeoForge 官方 installer（要求原版版本已就位）。
Future<String> runForgeInstaller(
  String mcDir,
  PreparedForgeInstaller prep, {
  required String mcVersion,
  void Function(DownloadTaskProgress)? onProgress,
  bool Function()? cancel,
}) async {
  final sep = Platform.pathSeparator;
  final cacheDir = '$mcDir${sep}launcher_cache';
  final neoForge = prep.neoForge;

  // installer 硬性要求 launcher_profiles.json，缺了就退出码 1。
  // 我们自己的启动器目录没有这个文件，补一份最小兼容配置再运行。
  ensureLauncherProfile(mcDir, mcVersion);
  onProgress?.call(
    const DownloadTaskProgress('安装', 0, 1, '运行安装器（可能需要 1–3 分钟）'),
  );
  final r = await runInstallerProcess(
    prep.javaPath,
    [
      '-jar',
      prep.jarPath,
      '--installClient',
      mcDir,
      // Forge 安装器启动时会先访问 files.minecraftforge.net 拉 mirrors.json，
      // 国内网络常挂死（直到看门狗杀进程）。显式指定 BMCLAPI 镜像可跳过该请求。
      if (!neoForge) ...['--mirror', 'https://bmclapi2.bangbang93.com/maven'],
    ],
    workingDirectory: mcDir,
    cancel: cancel,
  );
  final log = r.log;
  // 完整日志落盘：失败时供用户/反馈排查，避免只留 8 行丢掉真正原因。
  try {
    File('$cacheDir$sep${prep.fileId}-installer.log').writeAsStringSync(log);
  } catch (_) {
    // 日志落盘失败不应影响安装主流程。
  }
  if (r.cancelled) throw const NetCancelled();
  if (r.idleTimedOut) {
    throw Exception(
      '${neoForge ? 'NeoForge' : 'Forge'} ${installerStalledMessage(installerIdleTimeout)}',
    );
  }
  if (r.exitCode != 0) {
    throw Exception(forgeInstallerFailure(log, r.exitCode));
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

/// 预下载 `install_profile.json` 里声明的 Forge 支持库到 `libraries/`。
///
/// 官方 installer 缺少这些库时会自己逐个去 maven 拉：无进度输出、单连接，
/// 慢源下整个 `--installClient` 看起来就是卡死。这里用我们自己的多源 /
/// 校验 / 重试提前备好，installer 只需跑 processors。
/// 读不到清单或结构不含 libraries 时静默跳过（交给 installer 自己处理）。
Future<void> prefetchForgeProfileLibraries(
  String jarPath,
  String mcDir, {
  required DownloadSource source,
  void Function(DownloadTaskProgress)? onProgress,
  bool Function()? cancel,
  Future<void> Function()? gate,
  /// 同路径下载协调器：与 installVanilla 并行时共用，库文件大面积重叠。
  DownloadCoordinator? coordinator,
}) async {
  final sep = Platform.pathSeparator;
  final entries = <({String rel, String url, String sha1, int size})>[];
  try {
    final archive = ZipDecoder().decodeBytes(File(jarPath).readAsBytesSync());
    final seen = <String>{};
    void collect(ArchiveFile? f) {
      if (f == null) return;
      final decoded = jsonDecode(utf8.decode(f.content));
      if (decoded is! Map) return;
      final libs = decoded['libraries'];
      if (libs is! List) return;
      for (final raw in libs) {
        if (raw is! Map) continue;
        // 老式 install_profile 可能带仅服务端 / 客户端不需要的库。
        if (raw['clientreq'] == false || raw['serverOnly'] == true) continue;
        final name = '${raw['name'] ?? ''}';
        final downloads = raw['downloads'];
        Map<String, dynamic>? art;
        if (downloads is Map && downloads['artifact'] is Map) {
          art = Map<String, dynamic>.from(downloads['artifact'] as Map);
        }
        var rel = '${art?['path'] ?? ''}'.trim();
        if (rel.isEmpty) rel = mavenRelativePath(name);
        if (rel.isEmpty || !isSafeRelativeZipPath(rel)) continue;
        var url = '${art?['url'] ?? ''}'.trim();
        if (url.isEmpty) {
          final group = name.split(':').first;
          url = '${_mavenRepoFor(group)}$rel';
        }
        final size = (art?['size'] as num?)?.toInt() ?? 0;
        final sha1 = '${art?['sha1'] ?? ''}'.trim();
        if (!seen.add(rel.toLowerCase())) continue;
        entries.add((rel: rel, url: url, sha1: sha1, size: size));
        // 版本清单里的库也可能带 classifiers（natives 等）。
        if (downloads is Map && downloads['classifiers'] is Map) {
          for (final cls in (downloads['classifiers'] as Map).values) {
            if (cls is! Map) continue;
            var crel = '${cls['path'] ?? ''}'.trim();
            var curl = '${cls['url'] ?? ''}'.trim();
            if (crel.isEmpty || !isSafeRelativeZipPath(crel)) continue;
            // 清单没给 classifier 地址时，只能从主 artifact 地址里替换
            // `-<rel 文件名>` 段推出。推不出来就直接跳过：宁可让 installer
            // 自己按坐标去拉（它认坐标，我们不认），也不能把主 artifact
            // 的内容写进 classifier 路径——那是必然的校验失败 + 覆盖安装。
            if (curl.isEmpty) {
              if (url.isEmpty || !url.contains(rel)) continue;
              curl = url.replaceFirst(rel, crel);
            }
            if (curl.isEmpty) continue;
            if (!seen.add(crel.toLowerCase())) continue;
            entries.add((
              rel: crel,
              url: curl,
              sha1: '${cls['sha1'] ?? ''}'.trim(),
              size: (cls['size'] as num?)?.toInt() ?? 0,
            ));
          }
        }
      }
    }

    ArchiveFile? prof;
    ArchiveFile? ver;
    for (final f in archive.files) {
      if (f.name == 'install_profile.json') prof = f;
      if (f.name == 'version.json') ver = f;
    }
    // install_profile 是 installer 跑 processors 需要的工具库；
    // version.json 是最终游戏 profile 依赖（asm/jline/night-config 等）——
    // 缺了这些 installer 会自己单线程去官方 maven 拉，慢源下能卡好几分钟。
    collect(prof);
    collect(ver);
  } catch (_) {
    return;
  }
  if (entries.isEmpty) return;

  final libRoot = '$mcDir${sep}libraries';
  var done = 0;
  final failed = <({String rel, String url, String sha1, int size})>[];
  Future<void> one(({String rel, String url, String sha1, int size}) e) async {
    if (cancel?.call() == true) throw const NetCancelled();
    final out = '$libRoot$sep${e.rel.replaceAll('/', sep)}';
    try {
      await fetchFile(
        source,
        e.url,
        out,
        expectSize: e.size,
        hash: e.sha1.isEmpty ? null : e.sha1,
        cancel: cancel,
        gate: gate,
        coordinator: coordinator,
      );
      done++;
      onProgress?.call(DownloadTaskProgress(
        'Forge 支持库',
        done,
        entries.length,
        'Forge 支持库 $done/${entries.length}',
      ));
    } catch (err) {
      if (err is NetCancelled) rethrow;
      failed.add(e);
    }
  }

  onProgress?.call(DownloadTaskProgress(
    'Forge 支持库',
    0,
    entries.length,
    '准备 Forge 支持库（${entries.length} 个）',
  ));
  await runPool(entries, one, concurrency: 8, cancel: cancel);
  if (cancel?.call() == true) throw const NetCancelled();
  if (failed.isNotEmpty) {
    onProgress?.call(DownloadTaskProgress(
      'Forge 支持库',
      done,
      entries.length,
      '${failed.length} 个支持库失败，重试一轮',
    ));
    final retry = List.of(failed);
    failed.clear();
    await runPool(retry, one, concurrency: 4, cancel: cancel);
    if (cancel?.call() == true) throw const NetCancelled();
  }
  if (failed.isNotEmpty) {
    // 预取失败**不阻断**安装：installer 自己会认坐标去 maven 补拉（只是慢、
    // 没有进度输出）。以前这里直接 throw，把「几个库没抢下来」升级成
    // 「整个整合包装不上」——预取本来就只是提速优化，不该有否决权。
    onProgress?.call(DownloadTaskProgress(
      'Forge 支持库',
      done,
      entries.length,
      '${failed.length} 个支持库未预取成功，交由安装器自行补齐',
    ));
    return;
  }
  if (done >= entries.length) {
    onProgress?.call(DownloadTaskProgress(
      'Forge 支持库',
      entries.length,
      entries.length,
      'Forge 支持库就绪（${entries.length} 个）',
    ));
  }
}

/// Forge / NeoForge 安装：准备（下载 installer / mappings / 支持库）+ 执行。
Future<String> installForgeLike(
  String mcDir, {
  required String mcVersion,
  required String loaderVersion,
  required String javaPath,
  required bool neoForge,
  DownloadSource source = const DownloadSource(),
  void Function(DownloadTaskProgress)? onProgress,
  bool Function()? cancel,
  Future<void> Function()? gate,
}) async {
  final prep = await prepareForgeInstaller(
    mcDir,
    mcVersion: mcVersion,
    loaderVersion: loaderVersion,
    javaPath: javaPath,
    neoForge: neoForge,
    source: source,
    onProgress: onProgress,
    cancel: cancel,
    gate: gate,
  );
  return runForgeInstaller(
    mcDir,
    prep,
    mcVersion: mcVersion,
    onProgress: onProgress,
    cancel: cancel,
  );
}
