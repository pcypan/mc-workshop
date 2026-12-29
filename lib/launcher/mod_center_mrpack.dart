part of 'mod_center.dart';

/// 安装 Modrinth .mrpack：下载全部文件 + 复制 overrides 到当前实例目录。
///
/// 返回 (已安装文件数, 实例名)。不创建新版本，依赖加载器由用户先装好。
Future<(int, String)> installMrpack(
  String archivePath,
  String mcDir, {
  void Function(NetProgress)? onProgress,
  bool Function()? cancel,
  void Function(int failed)? onFailures,
  void Function(List<ModpackMissingFile> missing)? onMissing,
  List<String> versionRoots = const [],
}) async {
  final f = File(archivePath);
  if (!f.existsSync()) throw Exception('整合包文件不存在：$archivePath');
  final slim = await slimPackInIsolate(archivePath);
  return _installMrpackBytes(
    slim.bytes,
    mcDir,
    indexEntry: slim.manifestEntry ?? mrpackIndex,
    manifestJson: slim.manifestEntry == null
        ? null
        : _decodeManifestText(slim.manifestEntry!, slim.manifestJson),
    onProgress: onProgress,
    cancel: cancel,
    onFailures: onFailures,
    onMissing: onMissing,
    versionRoots: versionRoots,
  );
}

Future<(int, String)> _installMrpackBytes(
  List<int> bytes,
  String mcDir, {

  /// 索引在 zip 内的条目名（清单允许放在一级目录下）。
  String indexEntry = mrpackIndex,

  /// 清单所在目录前缀（'' 或 'MyPack/'），内容目录跟它同级。
  String packPrefix = '',

  /// 已由后台 isolate 解析好的清单；为空时回退到主线程解码 [bytes]
  /// （仅内部兜底用，正常入口都会传）。
  Map<String, dynamic>? manifestJson,

  /// 传入后把文件批量下载登记到统一下载管理页。
  DownloadManager? manager,
  void Function(NetProgress)? onProgress,
  bool Function()? cancel,
  void Function(int failed)? onFailures,
  void Function(List<ModpackMissingFile> missing)? onMissing,
  void Function(List<String> paths)? onOptionalMods,
  bool includeOptionalMods = false,
  bool requireVersion = true,
  List<String> versionRoots = const [],
  List<String> reuseModRoots = const [],
  Future<void> Function()? gate,
}) async {
  final Object idx = manifestJson ??
      (() {
        final zip = ZipDecoder().decodeBytes(bytes);
        return _packJsonFromEntry(zip, indexEntry);
      })();
  if (idx is! Map) throw Exception('mrpack 索引格式异常');
  final name = '${idx['name'] ?? 'modpack'}';
  final deps = idx['dependencies'];
  final requiredMc = deps is Map ? '${deps['minecraft'] ?? ''}' : '';
  if (requireVersion && !_hasInstalledVersion(requiredMc, mcDir, versionRoots)) {
    throw Exception('整合包需要 Minecraft $requiredMc，请先在游戏中心安装该版本及其加载器');
  }

  final rawFiles = idx['files'];
  final tasks = <NetFile>[];
  final parseMissing = <ModpackMissingFile>[];
  final optionalMods = <String>[];
  // 与汉化页共用的本地索引：目标目录 + 汉化工作目录 + 游戏库实例。
  // 扫描丢后台 isolate；命中的复用复制先收集，统一批量后台复制。
  final localIndex = await _scanLocalModIndexInIsolate([mcDir, ...reuseModRoots]);
  final reuse = _ReuseBatch();
  var reused = 0;
  if (rawFiles is List) {
    for (final e in rawFiles.whereType<Map<String, dynamic>>()) {
      final rel = '${e['path'] ?? ''}'.replaceAll('\\', '/');
      // PCL 同款 env 语义：client=unsupported 跳过、optional 不自动下载。
      final env = mrpackEnvClient(e);
      if (env == 'unsupported') continue;
      if (env == 'optional' && !includeOptionalMods) {
        optionalMods.add(rel);
        continue;
      }
      // 与整合包页签共用同一套白名单校验（release 下 assert 不可靠）。
      final out = rel.isEmpty ? null : safeModpackTarget(mcDir, rel);
      if (out == null) throw Exception('整合包含非法文件路径：$rel');
      final dec = _decideLocalReuse(
        localIndex,
        out,
        rel,
        size: (e['fileSize'] as num?)?.toInt() ?? 0,
      );
      if (dec.kind == _ReuseDecision.exists) {
        reused++;
        continue;
      }
      NetFile? buildTask() {
        return _mrpackNetFile(e, rel, out, parseMissing);
      }

      if (dec.kind == _ReuseDecision.copy) {
        reuse.defer(dec.src, out, () {
          final t = buildTask();
          if (t != null) tasks.add(t);
        });
        continue;
      }
      final t = buildTask();
      if (t != null) tasks.add(t);
    }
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
      ModpackMissingFile(p, '所有下载源均失败或校验不通过'),
  ];
  if (missing.isNotEmpty) onMissing?.call(missing);
  if (optionalMods.isNotEmpty) onOptionalMods?.call(optionalMods);

  var copied = 0;
  // overrides 解压与落盘整段丢后台 isolate：zip inflate 与逐文件写入
  // 都不再占主线程。
  copied =
      await _writeMrpackOverridesInIsolate(bytes, mcDir, packPrefix);
  return (tasks.length - failedCount + copied + reused, name);
}

/// 为 mrpack 清单条目构造下载任务。
///
/// 清单既没下载地址也没 SHA1（无法反查）时记入 [parseMissing] 并返回
/// null，由调用方决定是否提前返回；绝不静默丢弃。
NetFile? _mrpackNetFile(
  Map<String, dynamic> e,
  String rel,
  String out,
  List<ModpackMissingFile> parseMissing,
) {
  final hashes = e['hashes'];
  final sha = hashes is Map ? hashes['sha1'] as String? : null;
  final downloads = e['downloads'];
  final rawUrls =
      downloads is List ? downloads.whereType<String>().toList() : <String>[];
  // 统一源规则：清单里的每个下载地址都过 DlSources.forFile 展开/去重。
  final urls = <String>[];
  for (final u in rawUrls) {
    for (final resolved in DlSources.forFile(u)) {
      if (!urls.contains(resolved)) urls.add(resolved);
    }
  }
  if (urls.isEmpty) {
    // PCL 同款兜底：清单没给下载地址时用 sha1 从 Modrinth 反查，
    // 该端点 302 到真实 CDN，作为额外源交给 NetFile 自动回退。
    if (sha != null && sha.isNotEmpty && sha.length == 40) {
      urls.add('$_mrApi/version_file/$sha/download');
    } else {
      parseMissing.add(ModpackMissingFile(rel, '清单未提供下载地址或 SHA1'));
      return null;
    }
  }
  return NetFile(
    urls,
    out,
    checker: FileChecker(
      actualSize: (e['fileSize'] as num?)?.toInt() ?? 0,
      hash: sha,
    ),
  );
}

/// 后台把 mrpack 的 overrides/ 与 client-overrides/ 落到 [mcDir]。
///
/// 客户端侧同时接受 overrides/ 与 client-overrides/，忽略 server-overrides/；
/// 清单在一级目录下时（MyPack/modrinth.index.json），两个前缀都要带上清单
/// 前缀，同时保留裸前缀兜底。返回写入的文件数；非法路径抛 Exception。
Future<int> _writeMrpackOverridesInIsolate(
  List<int> bytes,
  String mcDir,
  String packPrefix,
) async {
  final r = await Isolate.run(() {
    try {
      final zip = ZipDecoder().decodeBytes(bytes);
      return (n: _writeMrpackOverrides(zip, mcDir, packPrefix), err: null);
    } catch (e) {
      return (n: 0, err: _isoErrText(e));
    }
  });
  if (r.err != null) throw Exception(r.err);
  return r.n;
}

/// [_writeMrpackOverridesInIsolate] 的同步实现（isolate 内执行）。
int _writeMrpackOverrides(Archive zip, String mcDir, String packPrefix) {
  final prefixes = <String>[
    if (packPrefix.isNotEmpty) ...[
      '${packPrefix}overrides/',
      '${packPrefix}client-overrides/',
    ],
    'overrides/',
    'client-overrides/',
  ];
  var copied = 0;
  for (final f in zip.files) {
    final n = f.name.replaceAll('\\', '/');
    if (n.endsWith('/')) continue;
    final low = n.toLowerCase();
    String? rel;
    for (final p in prefixes) {
      if (low.startsWith(p)) {
        rel = n.substring(p.length);
        break;
      }
    }
    if (rel == null || rel.isEmpty) continue;
    final out = safeModpackTarget(mcDir, rel);
    if (out == null) throw Exception('整合包 overrides 含非法路径：$rel');
    // mods 下已存在的 jar（通常是上一轮汉化产物）不被 overrides 覆盖，
    // 否则重装一次就把汉化抹掉；config 等其它文件照常更新。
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

/// isolate 内异常的纯文本：去掉 `Exception: ` 前缀，主线程还原时不会叠加。
String _isoErrText(Object e) {
  final s = '$e';
  return s.startsWith('Exception: ') ? s.substring(11) : s;
}
