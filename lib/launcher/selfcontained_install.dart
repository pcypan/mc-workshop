part of 'selfcontained_modpack.dart';

/// 一站式自包含安装。
///
/// [installRoot] 是玩家选的整合包安装目录；实际目标是 `<installRoot>/<包名>/`。
/// [searchRoots] 是可复制/校验的本地游戏根（游戏中心的 .minecraft 等）。
/// [javaPath] 仅在安装 Forge/NeoForge 加载器时需要。
Future<SelfContainedResult> installSelfContainedModpack(
  String archivePath,
  String installRoot, {
  required List<String> searchRoots,
  String javaPath = '',
  DownloadSource source = const DownloadSource(),
  void Function(NetProgress)? onProgress,
  bool Function()? cancel,
  /// 外层阶段会话的暂停门：传给本体/加载器/整合包文件下载。
  Future<void> Function()? gate,
  void Function(int failed)? onFailures,
  void Function(List<ModpackMissingFile> missing)? onMissing,
  StageReporter? onStage,
  void Function(List<String> paths)? onOptionalMods,

  /// 与一键汉化共用的 CurseForge 直链缓存（同一 dataDir 文件）。
  CfLinkCache? linkCache,

  /// 用户勾选后连 optional Mod 一起装。
  bool includeOptionalMods = false,

  /// 仅补下：跳过游戏本体/加载器准备与版本校验，只把 Mod 与 overrides
  /// 落到目标目录；之后点「继续安装」会复用这些文件，不重复下载。
  bool fetchOnly = false,

  /// 数据目录：用于把「汉化工作目录」加入 Mod 复用来源。
  ///
  /// 一键汉化会先把包解开、把整套 Mod 下到 `modpack_work/<包名>`；安装时
  /// 与汉化共用 [LocalModIndex] 判定，命中就复制过来，不重新下载，也不会
  /// 覆盖已经汉化过的 jar。为空时只复用目标目录与 [searchRoots]。
  String dataDir = '',
}) async {
  final req = await readPackRequirementInIsolate(archivePath);
  final rootProblem = installRootProblem(installRoot);
  if (rootProblem != null) throw InstallRootException(rootProblem);
  final sep = Platform.pathSeparator;
  final target = safeModpackTarget(
    installRoot,
    safePackFolderName(req.name),
  );
  if (target == null) throw Exception('整合包名不能作为目录：${req.name}');
  Directory(target).createSync(recursive: true);

  void report(String stage, int done, int total, String msg) {
    onStage?.call(stage, done, total, msg);
    onProgress?.call(NetProgress(stage, done, total, msg));
  }

  var gameSource = GameRootSource.downloaded; // 默认值，各分支会覆盖
  var ready = false;

  // 仅补下模式：游戏环境留到「继续安装」时再准备。
  // 已下载文件靠 NetFile 的哈希/大小校验复用，重跑不会重复下 600MB。
  if (fetchOnly) {
    gameSource = GameRootSource.reused; // 仅表示「目标目录已有待装文件」
    report('游戏本体', 1, 1, '仅补下模式：跳过游戏环境准备');
    report('加载器', 1, 1, '仅补下模式：跳过加载器');
  }

  // ① 整合包自带游戏根 —— 优先解压使用。
  if (!fetchOnly && req.bundled) {
    report('游戏本体', 0, 1, '整合包自带游戏版本，正在后台解压');
    await extractBundledGameRootWithRetry(
      archivePath,
      target,
      onRetry: (a, e) => report('游戏本体', 0, 1, '解压被占用，第 $a 次重试…'),
    );
    // 部分完整包版本 json 的 assets 字段留空，按包内实际索引补上，避免
    // 被 instance 体检误判为「环境不完整」而再次联网下载原版。文件遍历与
    // JSON 编解码是同步重活，走 runCpuTask 下放后台（测试环境自动回退）。
    await runCpuTask(() => normalizeBundledAssetIndexes(target));
    ready = hasManifestLoader(target, req);
    if (ready) {
      gameSource = GameRootSource.bundled;
      report('游戏本体', 1, 1, '整合包自带游戏版本已就绪');
      // 自带版本已含加载器，无需再走下载分支；显式标完成避免进度条挂 0%。
      report('加载器', 1, 1, '整合包自带加载器');
    }
  }

  // ② 本地已有完全相同的版本 + 加载器 —— 整棵复制（快、省流量、不串包）。
  if (!fetchOnly && !ready) {
    final exact = findExactInstance(searchRoots, req);
    if (exact != null) {
      report('游戏本体', 0, 1, '复制已安装的版本 ${exact.id}');
      // 整棵复制在 isolate 里跑：几千个文件同步读写会冻住界面。
      await copyGameRootInIsolate(
        gameRootOfInstance(exact) ??
            exact.dir.substring(0, exact.dir.lastIndexOf('$sep' 'versions$sep')),
        target,
        exact.id,
      );
      ready = hasManifestLoader(target, req);
      if (ready) {
        gameSource = GameRootSource.copied;
        report('游戏本体', 1, 1, '已复制本地同版本 ${exact.id}');
        report('加载器', 1, 1, '本地版本已含加载器');
      }
    }
  }

  // ③ 上面的实例已经就位（例如目标目录本身就是游戏根）——直接复用。
  // 但必须与清单一致：目标目录里躺着的可能只是上一次失败安装留下的
  // 原版 1.20.1，照样「有实例」，若无条件复用就会跳到装 Mod、
  // 静默跳过清单要求的 Forge，装完点启动才暴露成「缺加载器」。
  if (!fetchOnly && !ready) {
    final existing = scanInstances(target);
    if (hasManifestLoader(target, req)) {
      ready = true;
      gameSource = GameRootSource.reused;
      report('游戏本体', 1, 1, '复用目标目录版本');
      report('加载器', 1, 1, '复用目标目录加载器');
    } else if (existing.isNotEmpty) {
      report(
        '加载器',
        0,
        1,
        '目标目录的 ${existing.first.id} 与清单不一致，按清单补装 '
        '${req.loader} ${req.loaderVersion}',
      );
    }
  }

  // Mod + overrides 安装封装成独立任务：串行路径直接 await，下载分支里
  // 提前启动与原版 / 加载器并行。
  Future<(int, String)> runPackFiles({
    required bool requireVersion,
    bool Function()? cancelFn,
  }) async {
    final stop = cancelFn ?? cancel;
    report('整合包文件', 0, 1, '安装 mods 与 overrides');
    // 外层「整合包文件」跟随内层明细推进（下载 Mod / 解压 overrides…）。
    final packAgg = StageAggregator(report, '整合包文件');
    // Mod 复用来源与汉化页保持一致：目标目录、本地游戏根，以及这个包的
    // 汉化工作目录（`modpack_work/<包名>`）。汉化时下好的 jar 直接复制，
    // 已汉化的 jar 也原样保留，不再按清单 hash 重下覆盖。
    final reuseRoots = <String>{
      target,
      ...searchRoots,
      if (dataDir.trim().isNotEmpty) modpackWorkDir(dataDir, req.name),
    }..removeWhere((r) => r.trim().isEmpty);
    // 完整包没有 modrinth/manifest 清单，installModpack 会直接拒绝；
    // 这里的 mods/config/资源包都在 .minecraft/ 下，按完整包专用路径落盘。
    final (int count, String name) = req.fullPack
        ? (await installFullPackClientFilesWithRetry(
            archivePath,
            target,
            onRetry: (a, e) =>
                report('整合包文件', 0, 1, '解压被占用，第 $a 次重试…'),
          ), req.name)
        : await installModpack(
            archivePath,
            target,
            manager: DownloadManager.instance,
            versionRoots: [target, ...searchRoots],
            reuseModRoots: reuseRoots.toList(),
            gate: gate,
            onProgress: (p) {
              packAgg.feed(p.stage, p.done, p.total, p.message);
              report(p.stage, p.done, p.total, p.message);
            },
            cancel: stop,
            onFailures: onFailures,
            onMissing: onMissing,
            onOptionalMods: onOptionalMods,
            linkCache: linkCache,
            includeOptionalMods: includeOptionalMods,
            requireVersion: requireVersion,
          );
    report('整合包文件', 1, 1, '已安装 $count 个文件');
    packAgg.complete('已安装 $count 个文件');
    return (count, name);
  }

  (int, String)? parallelPackResult;

  // ④ 都没有：按依赖重新下载原版 + 对应加载器。
  if (!fetchOnly && !ready) {
    if (req.mcVersion.isEmpty) {
      throw Exception('整合包未声明 Minecraft 版本，无法自动准备游戏环境');
    }
    // ③.5 本地有同 MC 版本、但加载器版本不同：libraries 与 assets 和加载器
    // 无关，先整棵搬过来。installVanilla 对已存在的库与资源会跳过，于是这里
    // 从「重下 600MB 原版资源」变成「只补加载器」。
    // 典型的踩坑场景：同一页上一键汉化刚补下过 1.20.1，安装时却因为加载器
    // 小版本差一位就整套重下。
    final reuseSource = findReusableVanillaSource(searchRoots, req.mcVersion);
    final sharedRoot = reuseSource?.root;
    final sharedLabel = reuseSource?.label ?? '';
    // 外层「游戏本体」按内层子阶段取平均推进，避免外层一直 0% 像卡死。
    final gameAgg = StageAggregator(report, '游戏本体');
    if (sharedRoot != null) {
      gameAgg.feed('复用原版资源', 0, 1, '复用 $sharedLabel 的库与资源文件');
      // 400~600 MB 的 libraries/assets 复制放 isolate，避免安装页假死。
      final copied =
          await copySharedVanillaRootInIsolate(sharedRoot, target, req.mcVersion);
      if (copied > 0) {
        gameAgg.feed(
          '复用原版资源',
          1,
          1,
          '已复用 $copied 个文件，只需补客户端与加载器',
        );
      }
    }
    gameAgg.feed('客户端', 0, 1, '下载原版 ${req.mcVersion}');
    final versions = await fetchVersionManifest(source, cancel: cancel);
    final rv = versions.firstWhere(
          (v) => v.id == req.mcVersion,
          orElse: () => throw Exception('版本清单里没有 ${req.mcVersion}'),
        );

    final loader = _normalizeLoader(req.loader);
    final needForge = loader == 'forge' || loader == 'neoforge';

    // ---- 并行下载：原版、Forge 准备（installer / 映射 / 支持库）、
    // Mod + overrides 互不依赖，同时开跑，总时长取决于最慢一路（PCL 同款）。
    // 任一任务失败立即置 aborted，兄弟任务在下一个取消检查点退出，
    // 等全部收尾后抛出第一个错误，不留后台孤儿任务继续写盘。
    var aborted = false;
    bool stop() => cancel?.call() == true || aborted;
    Object? firstError;
    StackTrace? firstStack;
    Future<T?> guard<T>(Future<T> future) async {
      try {
        return await future;
      } catch (e, st) {
        if (firstError == null) {
          firstError = e;
          firstStack = st;
        }
        aborted = true;
        return null;
      }
    }

    // Mod 与 overrides 立刻开下，不等游戏本体和加载器。
    // requireVersion=false：清单要求的 MC 版本正在由本流程并行安装。
    final packJob = req.fullPack
        ? null
        : guard(runPackFiles(requireVersion: false, cancelFn: stop));

    // 原版依赖库与 Forge 支持库预取会并行跑，且两边的库文件大面积重叠
    // （Forge 的 version.json 里就含整套 Minecraft 库）。共用同一个下载
    // 协调器把「同一条目标路径」串行化，避免两个任务同时写同一个 .part
    // 互相删文件，最后双双校验失败。
    final fileCoord = DownloadCoordinator();

    Future<bool?>? vanillaJob;
    Future<PreparedForgeInstaller?>? forgePrepJob;
    StageAggregator? loaderAgg;
    if (needForge) {
      report('加载器', 0, 1, '安装 ${loader.toUpperCase()} ${req.loaderVersion}');
      loaderAgg = StageAggregator(report, '加载器');
      final agg = loaderAgg;
      forgePrepJob = guard(prepareForgeInstaller(
        target,
        mcVersion: req.mcVersion,
        loaderVersion: req.loaderVersion,
        javaPath: javaPath,
        neoForge: loader == 'neoforge',
        source: source,
        onProgress: (p) {
          agg.feed(p.stage, p.done, p.total, p.message);
          report(p.stage, p.done, p.total, p.message);
        },
        cancel: stop,
        gate: gate,
        coordinator: fileCoord,
      ));
    }
    vanillaJob = guard(installVanilla(
      target,
      rv,
      source,
      onProgress: (p) {
        gameAgg.feed(p.stage, p.done, p.total, p.message);
        report(p.stage, p.done, p.total, p.message);
      },
      cancel: stop,
      gate: gate,
      coordinator: fileCoord,
    ).then((_) => true));

    Future<Never> failFast() async {
      aborted = true;
      await Future.wait<void>([
        if (vanillaJob != null) vanillaJob.then((_) {}),
        if (forgePrepJob != null) forgePrepJob.then((_) {}),
        if (packJob != null) packJob.then((_) {}),
      ]);
      if (firstError != null) {
        Error.throwWithStackTrace(
          firstError!,
          firstStack ?? StackTrace.current,
        );
      }
      throw Exception('整合包安装失败');
    }

    final vanillaOk = await vanillaJob;
    if (vanillaOk != true || firstError != null) {
      await failFast();
    }
    gameAgg.complete('原版 ${req.mcVersion} 就绪');

    if (needForge) {
      final prep = await forgePrepJob;
      if (prep == null || firstError != null) {
        await failFast();
      }
      final agg = loaderAgg!;
      final runOk = await guard(runForgeInstaller(
        target,
        prep,
        mcVersion: req.mcVersion,
        onProgress: (p) {
          agg.feed(p.stage, p.done, p.total, p.message);
          report(p.stage, p.done, p.total, p.message);
        },
        cancel: stop,
      ).then((_) => true));
      if (runOk != true || firstError != null) {
        await failFast();
      }
      agg.complete('${loader.toUpperCase()} 安装完成');
    } else if (loader == 'fabric' || loader == 'quilt') {
      report('加载器', 0, 1, '安装 ${loader.toUpperCase()}');
      final agg = StageAggregator(report, '加载器');
      final fabOk = await guard(installFabricLike(
        target,
        mcVersion: req.mcVersion,
        quilt: loader == 'quilt',
        loaderVersion: req.loaderVersion,
        source: source,
        onProgress: (p) {
          agg.feed(p.stage, p.done, p.total, p.message);
          report(p.stage, p.done, p.total, p.message);
        },
        cancel: stop,
        gate: gate,
        coordinator: fileCoord,
      ).then((_) => true));
      if (fabOk != true || firstError != null) {
        await failFast();
      }
      agg.complete('${loader.toUpperCase()} 安装完成');
    }
    if (loader == 'vanilla') {
      report('加载器', 1, 1, '原版无需加载器');
    }

    if (packJob != null) {
      final res = await packJob;
      if (res == null || firstError != null) {
        await failFast();
      }
      parallelPackResult = res;
    }
    gameSource = GameRootSource.downloaded;
  }

  final (int count, String name) = parallelPackResult ??
      await runPackFiles(requireVersion: !fetchOnly);
  // 把清单里的版本要求留在包根：启动时若加载器仍缺（例如这次是「仅补下」），
  // 一键补装按清单装 forge-47.4.0，而不是去取该 MC 版本的最新 Forge。
  writePackRequirement(target, req);
  // 作者常在 options.txt 里启用包内没带的资源包（TheFool 有 7 条指向不存在的
  // `resources/xxx.zip`）。装完静默剔除这些空条目，避免游戏内报错刷屏。
  // 只删确认不存在的，判定失败一律保留。
  final pruned = pruneMissingResourcePacks(target);
  if (pruned.isNotEmpty) {
    report(
      '整合包文件',
      1,
      1,
      '已清理 ${pruned.length} 个不存在的资源包引用',
    );
  }
  report('完成', 1, 1, '已安装 $name → ${_baseName(target)}');
  return SelfContainedResult(
    fileCount: count,
    name: name,
    targetDir: target,
    source: gameSource,
  );
}
