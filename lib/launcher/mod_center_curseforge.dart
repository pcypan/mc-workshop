part of 'mod_center.dart';

/// 安装 CurseForge 整合包（manifest.zip）：按 projectID/fileID 解析下载地址。
///
/// 与一键汉化共用 [resolveCfModLink] 与 [CfLinkCache]：同一份 (pid,fid) 直链
/// 只查一次 API，两个入口都受益；API 拿不到下载地址时仍用 forgecdn 兜底。
Future<(int, String)> installCurseforgePack(
  String archivePath,
  String mcDir, {
  void Function(NetProgress)? onProgress,
  bool Function()? cancel,
  void Function(int failed)? onFailures,
  void Function(List<ModpackMissingFile> missing)? onMissing,
  void Function(List<String> paths)? onOptionalMods,
  CfLinkCache? linkCache,
  bool includeOptionalMods = false,
  bool requireVersion = true,
  List<String> versionRoots = const [],
}) async {
  final f = File(archivePath);
  if (!f.existsSync()) throw Exception('整合包文件不存在：$archivePath');
  final slim = await slimPackInIsolate(archivePath);
  return _installCurseforgeBytes(
    slim.bytes,
    mcDir,
    manifestEntry: slim.manifestEntry ?? 'manifest.json',
    manifestJson: slim.manifestEntry == null
        ? null
        : _decodeManifestText(slim.manifestEntry!, slim.manifestJson),
    onProgress: onProgress,
    cancel: cancel,
    onFailures: onFailures,
    onMissing: onMissing,
    onOptionalMods: onOptionalMods,
    linkCache: linkCache,
    includeOptionalMods: includeOptionalMods,
    requireVersion: requireVersion,
    versionRoots: versionRoots,
  );
}

/// 从 manifest.json 取 MC 版本：CurseForge 在 `minecraft.version`，
/// MCBBS（带 addons）在 `manifest.mcVersion` / `manifest.minecraftVersion`
/// 或新版 addons 数组的 `{"id":"game","version":"1.20.1"}` 里。
/// 供下载阶段校验版本用，避免双清单包取错 CF 字段。
String packManifestMcVersion(Map m) {
  if (manifestIsMcbbs(m)) {
    final v = mcbbsMcVersion(m);
    if (v.isNotEmpty) return v;
  }
  final minecraft = m['minecraft'];
  return minecraft is Map ? '${minecraft['version'] ?? ''}' : '';
}

/// 并发解析一批 (projectID, fileID) 的 CurseForge 直链。
///
/// 失败先整批重试一轮；仍未拿到的补一次项目 slug，把可点的手动下载页
/// 拼进缺失原因，绝不静默吞条目。解析不出来的计入 [parseMissing]，
/// 返回值只含成功的条目。
Future<List<CfModLink>> _resolveCfLinks(
  List<(int, int)> pending, {
  bool Function()? cancel,
  CfLinkCache? linkCache,
  void Function(NetProgress)? onProgress,
  required List<ModpackMissingFile> parseMissing,
}) async {
  if (pending.isEmpty) return const [];
  final links = List<CfModLink?>.filled(pending.length, null);
  final linkErrors = List<String?>.filled(pending.length, null);
  final poolErrors = <String>[];
  final totalSteps = pending.length;
  var done = 0;
  Future<void> resolveAt(int i) async {
    final (pid, fid) = pending[i];
    try {
      links[i] = await resolveCfModLink(
        pid,
        fid,
        cancel: cancel,
        cache: linkCache,
      );
    } catch (e) {
      // 异常不再抛给并发池被静默吞掉：按条目下标记下，重试与缺失清单
      // 都能带上具体原因与可点的手动下载页。
      linkErrors[i] = '$e';
    }
    done++;
    final shown = done > totalSteps ? totalSteps : done;
    onProgress?.call(NetProgress(
      '解析直链',
      shown,
      totalSteps,
      'CurseForge 直链 $shown/$totalSteps',
    ));
  }

  poolErrors.addAll(await runPool<int>(
    List<int>.generate(pending.length, (i) => i),
    resolveAt,
    concurrency: _kCfResolveConcurrency,
    cancel: cancel,
  ));
  // 第二轮重试：网络抖动/限流导致的失败通常在这一轮恢复。
  final retry = <int>[
    for (var i = 0; i < pending.length; i++)
      if (links[i] == null) i,
  ];
  if (retry.isNotEmpty) {
    poolErrors.addAll(await runPool<int>(
      retry,
      resolveAt,
      concurrency: _kCfResolveConcurrency,
      cancel: cancel,
    ));
  }
  // 仍未解析出来的：并发补 slug，拼上可直接点开的手动下载页链接。
  final stillFailed = <int>[
    for (var i = 0; i < pending.length; i++)
      if (links[i] == null) i,
  ];
  final missingNotes = List<String?>.filled(pending.length, null);
  poolErrors.addAll(await runPool<int>(
    stillFailed,
    (i) async {
      final (pid, fid) = pending[i];
      try {
        final slug = await resolveCfSlug(pid, cache: linkCache);
        missingNotes[i] =
            '解析下载地址失败（已重试）→ ${cfFilePageUrl(pid, fid, slug: slug)}';
      } catch (e) {
        missingNotes[i] = '解析下载地址失败（已重试）｜补项目名异常：$e';
      }
    },
    concurrency: _kCfResolveConcurrency,
    cancel: cancel,
  ));
  // 并发池兜底：worker 内已捕获常规异常；若进度回调等更外层仍抛出错误，
  // 也并入原因，避免条目被无声漏掉。
  final poolErrorNote =
      poolErrors.isEmpty ? null : '解析异常（已重试）：${poolErrors.first}';
  for (final i in stillFailed) {
    final (pid, fid) = pending[i];
    parseMissing.add(ModpackMissingFile(
      'CurseForge #$pid/$fid',
      missingNotes[i] ??
          (linkErrors[i] != null
              ? '解析异常（已重试）：${linkErrors[i]}'
              : poolErrorNote ?? '解析下载地址失败（已重试）'),
    ));
  }
  return [for (final l in links) ?l];
}

Future<(int, String)> _installCurseforgeBytes(
  List<int> bytes,
  String mcDir, {

  /// 清单在 zip 内的条目名（允许一级目录，如 MyPack/manifest.json）。
  String manifestEntry = 'manifest.json',

  /// 清单所在目录前缀（'' 或 'MyPack/'），overrides 与之同级。
  String packPrefix = '',

  /// 已由后台 isolate 解析好的清单；为空时回退到主线程解码 [bytes]。
  Map<String, dynamic>? manifestJson,

  DownloadManager? manager,
  void Function(NetProgress)? onProgress,
  bool Function()? cancel,
  void Function(int failed)? onFailures,
  void Function(List<ModpackMissingFile> missing)? onMissing,
  void Function(List<String> paths)? onOptionalMods,
  CfLinkCache? linkCache,
  bool includeOptionalMods = false,
  bool requireVersion = true,
  List<String> versionRoots = const [],
  List<String> reuseModRoots = const [],
  Future<void> Function()? gate,
}) async {
  final Map<String, dynamic> m = manifestJson ??
      (() {
        final zip = ZipDecoder().decodeBytes(bytes);
        ArchiveFile? manifestRec;
        for (final f in zip.files) {
          if (f.name == manifestEntry ||
              f.name.toLowerCase() == manifestEntry.toLowerCase()) {
            manifestRec = f;
            break;
          }
        }
        if (manifestRec == null) {
          throw Exception(
              '不是有效的 CurseForge 整合包（缺 $manifestEntry）');
        }
        final decoded = jsonDecode(utf8.decode(manifestRec.content));
        if (decoded is! Map) throw Exception('整合包清单格式异常');
        return Map<String, dynamic>.from(decoded);
      })();
  final name = '${m['name'] ?? 'modpack'}';
  final mcVersion = packManifestMcVersion(m);
  if (requireVersion && !_hasInstalledVersion(mcVersion, mcDir, versionRoots)) {
    throw Exception('整合包需要 Minecraft $mcVersion，请先在游戏中心安装该版本');
  }

  final raw = m['files'];
  final modsDir = '$mcDir${Platform.pathSeparator}mods';
  if (!Directory(modsDir).existsSync()) Directory(modsDir).createSync(recursive: true);
  final files = <CfModLink>[];
  final parseMissing = <ModpackMissingFile>[];
  final optionalMods = <String>[];
  if (raw is List) {
    final entries = raw.whereType<Map<String, dynamic>>().toList();
    // 先做纯解析（不联网）：过滤非法条目与 optional，收集要查直链的 (pid, fid)。
    final pending = <(int, int)>[];
    for (final e in entries) {
      final pid = (e['projectID'] as num?)?.toInt() ??
          int.tryParse('${e['projectID'] ?? ''}');
      final fid = (e['fileID'] as num?)?.toInt() ??
          int.tryParse('${e['fileID'] ?? ''}');
      if (pid == null || fid == null) {
        parseMissing.add(
            ModpackMissingFile('projectID=${e['projectID']}/fileID=${e['fileID']}', '清单缺少 ID'));
        continue;
      }
      // PCL 同款：required=false 不自动安装，回调给用户自行决定。
      if (e['required'] == false && !includeOptionalMods) {
        optionalMods.add('CurseForge #$pid/$fid');
        continue;
      }
      pending.add((pid, fid));
    }
    // 并发解析直链：镜像没有批量端点，只能逐个查，但不必串行 await。
    // 失败重试与缺失清单在 _resolveCfLinks 里统一处理（CurseForge 与 MCBBS
    // 两个分支共用，避免两套直链解析各写一份、行为逐渐分叉）。
    files.addAll(await _resolveCfLinks(
      pending,
      cancel: cancel,
      linkCache: linkCache,
      onProgress: onProgress,
      parseMissing: parseMissing,
    ));
  }
  final tasks = <NetFile>[];
  // 与汉化页共用同一索引：同一 Mod 换个文件名、或已被汉化改写，都按
  // 身份键命中后直接复用，不再下载第二份（同名两份会让游戏 modId 冲突崩溃）。
  // 扫描与复制都在后台 isolate，主线程只做判定。
  final localIndex = await _scanLocalModIndexInIsolate([mcDir, ...reuseModRoots]);
  final reuse = _ReuseBatch();
  var reused = 0;
  for (final f in files) {
    final name = f.fileName.split(RegExp(r'[\\/]')).last;
    final out = safeModpackTarget(modsDir, name);
    if (out == null) {
      parseMissing.add(ModpackMissingFile(name, '非法文件名'));
      continue;
    }
    final dec = _decideLocalReuse(localIndex, out, 'mods/$name', size: f.size);
    if (dec.kind == _ReuseDecision.exists) {
      reused++;
      continue;
    }
    NetFile buildTask() => NetFile(
          DlSources.forFile(f.url),
          out,
          checker: FileChecker(actualSize: f.size),
        );

    if (dec.kind == _ReuseDecision.copy) {
      reuse.defer(dec.src, out, () => tasks.add(buildTask()));
      continue;
    }
    tasks.add(buildTask());
  }
  reused += await reuse.flush();
  final int failedCount;
  final List<String> failedPaths;
  final bool wasCancelled;
  if (manager != null) {
    final session = await manager.runNetTask(
      '下载整合包文件（$name）',
      tasks,
      concurrency: _kPackDownloadConcurrency,
      onProgress: onProgress,
      cancel: cancel,
      gate: gate,
    );
    wasCancelled = session.cancelled;
    final failed = session.items
        .where((e) => e.status == DownloadItemStatus.failed)
        .toList();
    failedCount = failed.length;
    failedPaths = failed.map((e) => e.path ?? e.id).toList();
  } else {
    final task = NetTask(tasks);
    await task.run(
      concurrency: _kPackDownloadConcurrency,
      onProgress: onProgress,
      cancel: cancel,
      gate: (j) async {
        if (gate != null) await gate();
      },
    );
    wasCancelled = task.isCancelled;
    failedCount = task.failed;
    failedPaths = task.failedFiles;
  }
  if (wasCancelled) throw const NetCancelled();
  if (failedCount > 0) onFailures?.call(failedCount);
  final missing = <ModpackMissingFile>[
    ...parseMissing,
    for (final p in failedPaths)
      ModpackMissingFile(p.split(RegExp(r'[\\/]')).last, '所有下载源均失败或校验不通过'),
  ];
  if (missing.isNotEmpty) onMissing?.call(missing);
  if (optionalMods.isNotEmpty) onOptionalMods?.call(optionalMods);

  // overrides 提取与落盘整段丢后台 isolate：zip inflate + 逐文件写入不再
  // 占主线程。
  final copied = await _writeCurseforgeOverridesInIsolate(
    bytes,
    mcDir,
    m,
    packPrefix,
  );
  return (tasks.length - failedCount + copied + reused, name);
}

/// 后台把 CurseForge 清单包里的 overrides 内容落到 [mcDir]。
/// 返回写入的文件数；非法路径抛 Exception。
Future<int> _writeCurseforgeOverridesInIsolate(
  List<int> bytes,
  String mcDir,
  Map<String, dynamic> m,
  String packPrefix,
) async {
  final r = await Isolate.run(() {
    try {
      final zip = ZipDecoder().decodeBytes(bytes);
      return (
        n: _writeCurseforgeOverrides(zip, mcDir, m, packPrefix),
        err: null,
      );
    } catch (e) {
      return (n: 0, err: _isoErrText(e));
    }
  });
  if (r.err != null) throw Exception(r.err);
  return r.n;
}

/// [_writeCurseforgeOverridesInIsolate] 的同步实现（isolate 内执行）。
int _writeCurseforgeOverrides(
  Archive zip,
  String mcDir,
  Map<String, dynamic> m,
  String packPrefix,
) {
  // manifest 里 overrides 可写成 "overrides/sub"：整段都是包内前缀，
  // 剥掉它之后才是相对游戏根目录的路径（旧实现 replaceAll('/', '') 是错的）。
  final ovParts = '${m['overrides'] ?? 'overrides'}'
      .replaceAll('\\', '/')
      .split('/')
      .where((s) => s.isNotEmpty && s != '.' && s != '..')
      .toList();
  // 清单可能在一级目录下（MyPack/manifest.json），overrides 与之同级。
  var prefix = '$packPrefix${ovParts.isEmpty ? 'overrides' : ovParts.join('/')}/';

  // 兼容「展平的 CurseForge 包」：一键汉化的重打包产物把 overrides 内容
  // 提到了 zip 根（mods/、config/、kubejs/ 直接位于顶层），但 manifest 的
  // overrides 字段还写着 "overrides"。严格按前缀匹配会一个文件都取不到，
  // 装出来的实例只有从 CF 下的 Mod，没有配置/资源包，游戏起来就是一堆
  // 默认配置。若包内没有任何该前缀条目，就按「已展平」处理——把清单同级
  // 的内容当 overrides 读，同时排除 manifest / modlist 这些清单文件。
  final prefixLow = prefix.toLowerCase();
  final hasPrefixed = zip.files.any(
    (f) => f.name.replaceAll(r'\', '/').toLowerCase().startsWith(prefixLow),
  );
  final flattened = !hasPrefixed;
  if (flattened) prefix = '';
  const rootMeta = <String>{
    'manifest.json',
    'modlist.html',
    'modrinth.index.json',
    'mcbbs.packmeta',
    'mmc-pack.json',
    'modpack.json',
  };
  var copied = 0;
  for (final f in zip.files) {
    final n = f.name.replaceAll(r'\', '/');
    if (n.endsWith('/')) continue;
    String rel;
    if (flattened) {
      // 展平包：内容与清单同级。清单带目录前缀时先剥掉前缀，
      // 否则会把 MyPack/mods/xx.jar 原样铺进实例根目录。
      rel = n;
      if (packPrefix.isNotEmpty) {
        if (!n.toLowerCase().startsWith(packPrefix.toLowerCase())) continue;
        rel = n.substring(packPrefix.length);
      }
      if (rel.isEmpty || rootMeta.contains(rel.toLowerCase())) continue;
    } else {
      if (!n.toLowerCase().startsWith(prefixLow)) continue;
      rel = n.substring(prefix.length);
      if (rel.isEmpty) continue;
    }
    final out = safeModpackTarget(mcDir, rel);
    if (out == null) throw Exception('整合包 overrides 含非法路径：$rel');
    // mods 下已存在的 jar（通常是上一轮汉化产物）不被 overrides 覆盖。
    if (rel.toLowerCase().startsWith('mods/') && File(out).existsSync()) {
      continue;
    }
    final parent = Directory(File(out).parent.path);
    if (!parent.existsSync()) parent.createSync(recursive: true);
    File(out).writeAsBytesSync(f.content);
    copied++;
  }
  return copied;
}
