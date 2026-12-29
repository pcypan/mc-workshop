part of 'downloader.dart';

/// 资源索引后台检查的结果。
class AssetIndexUpdateResult {
  /// 是否真的替换了本地索引文件。
  final bool updated;
  /// 面向日志的简短说明（成功 / 已是最新 / 无下载地址）。
  final String detail;

  const AssetIndexUpdateResult({
    required this.updated,
    required this.detail,
  });
}

/// 后台检查并按需更新资源索引。
///
/// 与启动体检的「缺失才下载」不同：这里的目的是让已安装的索引保持最新
/// （PCL AssetsIndexExistsBehaviour 的后台态）。写入走 `<目标>.tmp` 临时文件，
/// 校验通过后才复制到目标位置；下载/校验失败时**保留旧索引**，绝不破坏
/// 正在使用的文件，也不阻塞启动流程。
///
/// [force] 对应「总是下载」策略：忽略本地已有文件强制刷新。
Future<AssetIndexUpdateResult> refreshAssetIndexInBackground(
  String mcDir,
  String versionId, {
  bool force = false,
  bool useMirror = true,
  bool Function()? cancel,
}) async {
  final sep = Platform.pathSeparator;
  final meta = VersionMeta.load('$mcDir${sep}versions', versionId);
  final id = resolveAssetIndexId(meta);
  final target = '$mcDir${sep}assets${sep}indexes$sep$id.json';

  final rawAi = meta.raw['assetIndex'];
  final ai = rawAi is Map ? Map<String, dynamic>.from(rawAi) : null;
  final url = meta.assetIndexUrl ?? ai?['url'] as String?;
  if (url == null || url.isEmpty) {
    return AssetIndexUpdateResult(
      updated: false,
      detail: '版本 $versionId 没有资源索引下载地址，跳过后台更新',
    );
  }
  final size = (ai?['size'] as num?)?.toInt() ?? 0;
  final hash = ai?['sha1'] as String?;
  final checker = FileChecker(
    minSize: size > 0 ? size : 1,
    actualSize: size,
    hash: hash,
    isJson: true,
  );
  if (!force && checker.verify(target) == null) {
    return const AssetIndexUpdateResult(
      updated: false,
      detail: '资源索引已是最新',
    );
  }

  final tmp = '$target.tmp';
  try {
    await fetchFile(
      DownloadSource(useMirror: useMirror),
      url,
      tmp,
      expectSize: size,
      hash: hash,
      cancel: cancel,
    );
    final bad = checker.verify(tmp);
    if (bad != null) throw Exception('临时索引校验失败：$bad');
    Directory(File(target).parent.path).createSync(recursive: true);
    // Windows 下 rename 不能覆盖已存在文件：先移走旧文件再复制。
    // 走到这里说明新索引已完整校验通过，旧文件不再需要。
    final old = File('$target.old');
    final targetFile = File(target);
    if (targetFile.existsSync()) {
      if (old.existsSync()) old.deleteSync();
      targetFile.renameSync(old.path);
    }
    try {
      File(tmp).copySync(target);
      if (old.existsSync()) old.deleteSync();
    } catch (e) {
      // 复制失败时把旧文件还原，绝不留下「索引缺失」的中间态。
      if (old.existsSync() && !targetFile.existsSync()) {
        old.renameSync(target);
      }
      rethrow;
    }
    return AssetIndexUpdateResult(
      updated: true,
      detail: '资源索引 $id 已后台更新',
    );
  } catch (e) {
    return AssetIndexUpdateResult(
      updated: false,
      detail: '资源索引后台更新失败（保留旧文件）：$e',
    );
  } finally {
    try {
      final f = File(tmp);
      if (f.existsSync()) f.deleteSync();
    } catch (_) {}
  }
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
  /// 协作式暂停门：暂停时停在分块/下一个请求前，恢复或取消后继续。
  Future<void> Function()? gate,
  /// 同路径下载协调器：与 Forge 支持库预取并行时共用，避免并发写同一 `.part`。
  DownloadCoordinator? coordinator,
  bool includeAssets = true,
}) async {
  final sep = Platform.pathSeparator;
  void report(String stage, int done, int total, String msg) =>
      onProgress?.call(DownloadTaskProgress(stage, done, total, msg));

  report('版本描述', 0, 1, '获取 ${version.id} 的 version json');
  // 镜像挂掉时回退官方：这一步没有兜底的话，整个安装会卡死在第一阶段。
  var metaJson = await _getJsonWithFallback(
    source,
    version.url,
    cancel: cancel,
  );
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
      gate: gate,
      coordinator: coordinator,
      onBytes: (d, t) => report('客户端', d, t, '下载 ${version.id}.jar'),
    );
    report('客户端', 1, 1, '客户端就绪');
  }

  // ---- libraries（只下当前平台规则通过的）----
  final libs = meta
      .librariesFor(OsContext.windows, const {})
      .where((l) => !l.needsNativeExtraction)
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
      // 版本元数据自带 sha1/size，必须传给 FileChecker：此前全新安装只做
      // 「>1 字节」的最小检查，镜像返回截断/错误内容会被当成成功装进游戏。
      await fetchFile(
        source,
        url,
        out,
        expectSize: (lib.artifact?['size'] as num?)?.toInt() ?? 0,
        hash: lib.artifact?['sha1'] as String?,
        cancel: cancel,
        gate: gate,
        coordinator: coordinator,
      );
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
    gate: gate,
    coordinator: coordinator,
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
  // 同一批共享通道健康：某源连续失败后改用其它源，而不是拿同一条死链路
  // 把 3600 个对象挨个撞一遍；限速令牌也接上，避免绕开全局限速。
  final health = ChannelHealth();
  Future<void> downloadOne((String, String, int) it) async {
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
      // 资源索引里的 hash 就是文件内容 SHA1（路径也是由它拼出来的），
      // 必须传入校验；否则镜像返回错误内容会静默写进 objects 缓存。
      hash: hash,
      cancel: cancel,
      gate: gate,
      health: health,
      throttle: DownloadLimiter.instance.take,
      coordinator: coordinator,
    );
    done++;
    if (done % 20 == 0) {
      report('资源文件', done, entries.length, '已下载 $done/${entries.length}');
    }
  }

  final failed = <(String, String, int)>[];
  Future<void> runBatch(List<(String, String, int)> batch, int conc) =>
      runPool(
        batch,
        (it) async {
          try {
            await downloadOne(it);
          } catch (_) {
            failed.add(it);
          }
        },
        concurrency: conc,
        cancel: cancel,
      ).then((_) {});

  await runBatch(entries, 16);
  // 失败重试一轮：网络抖动、限流、镜像 5xx 都会让单个对象失败，
  // 单次尝试就放弃正是以前「只下到 186/3637 却报成功」的原因。
  if (failed.isNotEmpty && cancel?.call() != true) {
    report(
      '资源文件',
      done,
      entries.length,
      '${failed.length} 个失败，重试一轮（并发降到 4）',
    );
    final retry = List<(String, String, int)>.of(failed);
    failed.clear();
    await runBatch(retry, 4);
  }

  if (failed.isNotEmpty) {
    final msg =
        '资源文件缺失 ${failed.length}/${entries.length} 个（重试后仍失败）';
    report('资源文件', done, entries.length, msg);
    // 缺资源不是「小瑕疵」：启动时会退回默认皮肤/字体、部分方块显示紫黑，
    // 严重时直接在初始化阶段崩。以前这里只打一行日志就正常返回，
    // 上层以为装好了，玩家点启动才发现打不开。失败率超过 1%（且 >5 个）
    // 就直接判安装失败，把选择权留给玩家，而不是假装成功。
    final threshold = entries.length * 0.01;
    if (failed.length > 5 && failed.length > threshold) {
      throw Exception('$msg：请检查网络或改用镜像后重试安装');
    }
  } else {
    report(
      '资源文件',
      done,
      entries.length,
      '资源就绪：$done/${entries.length}（已有 $skipped）',
    );
  }
}
