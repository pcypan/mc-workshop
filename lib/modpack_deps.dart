part of 'modpack_tab.dart';

extension _ModpackDeps on _ModpackTabState {
  /// assets ~127MB + libraries ~75MB）。两边口径统一后，安装阶段命中
  /// [findExactInstance] / [findSharedVanillaRoot] 直接复用，不再重下。
  String get _depInstallTarget {
    final info = _info;
    if (info == null || !info.ok) return '';
    final root = widget.cfg.modpackInstallRoot();
    if (root.trim().isEmpty) return '';
    return safeModpackTarget(root, safePackFolderName(info.name)) ?? '';
  }

  /// 本机可用于复用原版资源的游戏根，与安装卡片传给
  /// `installSelfContainedModpack` 的搜索源保持同一口径（安装根、当前游戏根、
  /// 游戏库、历史打开过的 .minecraft，以及扫盘发现的外部启动器根）。
  Future<List<String>> _localGameSearchRoots() async {
    final roots = <String>{widget.cfg.modpackInstallRoot(), _mcDir};
    try {
      final store = LauncherStore.load(widget.cfg.dataDir);
      roots.add(store.minecraftDir);
      for (final e in store.gameLibrary) {
        roots.add(e.root);
      }
      roots.addAll(
        GameRootDiscovery.rootsFromHistory(store.assetIndexCheckedAt.keys),
      );
    } catch (_) {
      // 读启动器配置失败不影响按已有路径继续找。
    }
    try {
      roots.addAll(
        await GameRootDiscovery.discover(dataDir: widget.cfg.dataDir),
      );
    } catch (_) {
      // 扫盘失败不阻塞依赖准备。
    }
    roots.removeWhere((r) => r.trim().isEmpty);
    return roots.toList();
  }

  /// 下载必要依赖类：把整合包声明的 Minecraft 版本 + 加载器装进
  /// **整合包最终安装位置**（见 [_depInstallTarget]）。
  /// 本机已有完全一致的可启动实例时不会重复下载。
  ///
  /// [onPhaseProgress] 供一键汉化流水线把下载进度并入「补下资源」阶段。
  Future<void> _downloadDependencies({
    void Function(double ratio, String detail)? onPhaseProgress,
  }) async {
    final info = _info;
    if (info == null || !info.ok) {
      widget.onWarn('请先选择有效的整合包');
      return;
    }
    if (info.mcVersion.isEmpty) {
      widget.onWarn('整合包未声明 Minecraft 版本，无法自动下载必要依赖');
      return;
    }
    // 依赖装到整合包最终安装位置，而不是当前实例目录：安装阶段的目标就是
    // 这里，装对了位置安装时才能直接复用、不重下（见 [_depInstallTarget]）。
    final depRoot = _depInstallTarget;
    if (depRoot.isEmpty) {
      widget.onWarn('请先在「游戏启动 → 设置」里设置整合包安装目录');
      return;
    }
    final workProblem = _workDirProblem();
    if (workProblem.isNotEmpty) {
      widget.onWarn(workProblem);
      return;
    }
    final loaderKind = normalizeLoaderKind(info.loader);
    final loaderVer = loaderKind == 'vanilla'
        ? ''
        : extractLoaderVersion(info.loader);
    final req = PackRequirement(
      name: info.name,
      mcVersion: info.mcVersion,
      loader: loaderKind,
      loaderVersion: loaderVer,
      bundled: false,
    );
    // 依赖已齐时给出提示，不重复下载。
    // 用与安装链路相同的 hasManifestLoader 判定：Forge 版本的 client.jar
    // 在父版本目录（inheritsFrom），只看版本目录内 jar 会误判成「缺依赖」。
    // PCL/HMCL 完整包自带 .minecraft/versions 时，一键汉化只处理包内文件，
    // 不需要为了「将来能安装」把原版资源文件（约 3600 个）再下一遍。
    final gameRootReady = hasManifestLoader(depRoot, req);
    final packRootReady = packRootHasEnvironment(
      _unpackDir ?? '',
      info.mcVersion,
      loaderKind,
      loaderVer,
    );
    if (gameRootReady || packRootReady) {
      final where = packRootReady && !gameRootReady ? '（整合包自带）' : '';
      widget.onLog(
        '必要依赖已就绪$where：Minecraft ${info.mcVersion}'
        '${info.loader.isNotEmpty ? ' · ${info.loader}' : ''}',
      );
      return;
    }
    // 解包目录结构不规范时，读原始 zip 内的版本 json 兜底，避免
    // 「检查卡说已齐、流水线却在下 3600 个原版资源」。这一步放后台 isolate，
    // 只在前面都没识别到时才跑，正常完整包不会为此再读一遍 1~2 GB 大包。
    final zipReady = await zipPackHasEnvironmentInIsolate(
      _packPath ?? '',
      info.mcVersion,
      loaderKind,
      loaderVer,
    );
    if (zipReady) {
      widget.onLog(
        '必要依赖已就绪（整合包自带）：Minecraft ${info.mcVersion}'
        '${info.loader.isNotEmpty ? ' · ${info.loader}' : ''}',
      );
      return;
    }

    _refreshUi(() {
      _resourceDownloading = 'dependency';
      _cancelRequested = false; // 取消标记与流水线共用，开始前复位避免误取消。
      _depProgress = 0;
      _depStage = '正在读取版本清单…';
      _status = '正在下载必要依赖：Minecraft ${info.mcVersion}…';
    });
    // 登记成 PCL 式阶段会话：下载管理页与本页内嵌卡片都能看到逐阶段进度。
    //
    // 只预置「版本清单」这一个真正会上报的阶段：installVanilla / install*Like
    // 内部报的是「版本描述 / 客户端 / 依赖库 / 资源索引 / 加载器」等名字，
    // 预置「原版」这类不存在的名字会留下永远 0% 的僵尸阶段，失败时还会被
    // tracker.fail 一并标红，看起来像「4 个阶段全失败」。
    final tracker = DownloadManager.instance.startStaged(
      '整合包依赖 · Minecraft ${info.mcVersion}',
      stages: const ['版本清单'],
    );
    _pipelineSessions.add(tracker.session);
    final source = const DownloadSource();
    bool cancel() => _cancelRequested || tracker.cancelled;
    try {
      Directory(depRoot).createSync(recursive: true);
      // ⓪ 先复用本机已有版本，避免明明本地有 1.20.1 却整套重下 600MB。
      // 与安装链路 installSelfContainedModpack 用同一套查找/复制函数。
      final searchRoots = await _localGameSearchRoots();
      final exact = findExactInstance(searchRoots, req);
      if (exact != null) {
        final srcRoot = gameRootOfInstance(exact);
        if (srcRoot != null) {
          tracker.report(
            const DownloadTaskProgress('复用原版资源', 0, 1, '复制本地同版本实例中的文件…'),
          );
          final copied = await copyGameRootInIsolate(
            srcRoot,
            depRoot,
            exact.id,
          );
          if (hasManifestLoader(depRoot, req)) {
            onPhaseProgress?.call(0.5, '必要依赖就绪（已复用本地版本）');
            tracker.report(
              const DownloadTaskProgress('复用原版资源', 1, 1, '已复用本地同版本实例'),
            );
            tracker.finish();
            if (!mounted) return;
            _refreshResources();
            _refreshUi(() {
              _depProgress = 1;
              _depStage = '完成：复用本地 ${exact.id}';
              _status = '必要依赖已复用本地同版本实例：${exact.id}';
            });
            widget.onLog(
              '必要依赖复用本地同版本实例：${exact.id}（复制 $copied 个文件，未联网下载）→ $depRoot',
            );
            return;
          }
        }
      }
      final reuseSource = findReusableVanillaSource(
        searchRoots,
        info.mcVersion,
      );
      if (reuseSource != null) {
        tracker.report(
          DownloadTaskProgress(
            '复用原版资源',
            0,
            1,
            '复用 ${reuseSource.label} 的库与资源文件…',
          ),
        );
        final copied = await copySharedVanillaRootInIsolate(
          reuseSource.root,
          depRoot,
          info.mcVersion,
        );
        if (copied > 0) {
          widget.onLog(
            '必要依赖复用本地原版资源：${reuseSource.label}（复制 $copied 个文件，免下 assets/libraries）',
          );
        }
        tracker.report(
          DownloadTaskProgress(
            '复用原版资源',
            1,
            1,
            '已复用 ${reuseSource.label} 的库与资源',
          ),
        );
        onPhaseProgress?.call(0.1, '复用本地资源 ${reuseSource.label}');
        if (mounted) {
          _refreshUi(() {
            _depProgress = 0.1;
            _depStage = '已复用 ${reuseSource.label} 的库与资源';
            _status = '正在复用本地原版资源：${reuseSource.label}';
          });
        }
      }
      // ① 原版：从版本清单找到目标版本。
      tracker.report(const DownloadTaskProgress('版本清单', 0, 1, '获取版本清单…'));
      final versions = await fetchVersionManifest(source, cancel: cancel);
      tracker.report(const DownloadTaskProgress('版本清单', 1, 1, '版本清单就绪'));
      final rv = versions.where((v) => v.id == info.mcVersion).toList();
      if (rv.isEmpty) {
        widget.onWarn('版本清单里没有 ${info.mcVersion}，请确认版本号是否正确');
        tracker.fail('版本清单里没有 ${info.mcVersion}');
        return;
      }
      final target = rv.firstWhere((v) => v.isRelease, orElse: () => rv.first);
      await installVanilla(
        depRoot,
        target,
        source,
        onProgress: (p) {
          tracker.report(p);
          // 原版占依赖下载的 0~0.7，加载器占 0.7~1.0。
          // 补下阶段内部：依赖整体占 0~0.5，其中原版占前半。
          onPhaseProgress?.call(
            p.ratio * 0.25,
            '原版 · ${p.stage} ${p.done}/${p.total}',
          );
          if (!mounted) return;
          _refreshUi(() {
            _depProgress = p.ratio * 0.7;
            _depStage = '原版 · ${p.stage} ${p.done}/${p.total}';
            _status = '必要依赖 · ${p.stage} ${p.done}/${p.total}';
          });
        },
        cancel: cancel,
        gate: tracker.gate.gate,
      );

      // ② 加载器：Forge/NeoForge 需要 Java，Fabric/Quilt 不需要。
      if (loaderKind == 'forge' || loaderKind == 'neoforge') {
        final store = LauncherStore.load(widget.cfg.dataDir);
        // 与安装链路共用同一套 Java 解析：用户没在设置里手动指定时按版本
        // 自动探测本机运行时，不能因为「没选过」就把补下卡死在第一步。
        final installerJava = await resolveInstallerJava(
          depRoot,
          info.mcVersion,
          store.javaPath,
        );
        if (!installerJava.ok) {
          widget.onWarn(
            '安装 ${loaderKind.toUpperCase()} 需要 Java ${installerJava.need}，'
            '本机没探测到可用运行时，请到「游戏启动 → 设置」指定 java.exe',
          );
          tracker.fail('缺少 Java ${installerJava.need}');
          return;
        }
        await installForgeLike(
          depRoot,
          mcVersion: info.mcVersion,
          loaderVersion: loaderVer,
          javaPath: installerJava.path,
          neoForge: loaderKind == 'neoforge',
          source: source,
          onProgress: (p) {
            tracker.report(p);
            // 补下阶段内部：加载器占 0.25~0.5。
            onPhaseProgress?.call(
              0.25 + p.ratio * 0.25,
              '加载器 · ${p.stage} ${p.done}/${p.total}',
            );
            if (!mounted) return;
            _refreshUi(() {
              _depProgress = 0.7 + p.ratio * 0.3;
              _depStage = '加载器 · ${p.stage} ${p.done}/${p.total}';
              _status = '加载器 · ${p.stage} ${p.done}/${p.total}';
            });
          },
          cancel: cancel,
          gate: tracker.gate.gate,
        );
      } else if (loaderKind == 'fabric' || loaderKind == 'quilt') {
        await installFabricLike(
          depRoot,
          mcVersion: info.mcVersion,
          quilt: loaderKind == 'quilt',
          loaderVersion: loaderVer,
          source: source,
          onProgress: (p) {
            tracker.report(p);
            // 补下阶段内部：加载器占 0.25~0.5。
            onPhaseProgress?.call(
              0.25 + p.ratio * 0.25,
              '加载器 · ${p.stage} ${p.done}/${p.total}',
            );
            if (!mounted) return;
            _refreshUi(() {
              _depProgress = 0.7 + p.ratio * 0.3;
              _depStage = '加载器 · ${p.stage} ${p.done}/${p.total}';
              _status = '加载器 · ${p.stage} ${p.done}/${p.total}';
            });
          },
          cancel: cancel,
          gate: tracker.gate.gate,
        );
      }
      onPhaseProgress?.call(0.5, '必要依赖就绪');
      tracker.finish();
      if (!mounted) return;
      _refreshResources();
      _refreshUi(() {
        _depProgress = 1;
        _depStage =
            '完成：Minecraft ${info.mcVersion}'
            '${info.loader.isNotEmpty ? ' · ${info.loader}' : ''}';
        _status = '必要依赖已下载到 $depRoot';
      });
      widget.onLog(
        '必要依赖下载完成：Minecraft ${info.mcVersion} · ${info.loader} → $depRoot',
      );
    } catch (e) {
      tracker.fail(e);
      if (!mounted) return;
      widget.onWarn('下载必要依赖失败：$e');
      _refreshUi(() => _status = '下载必要依赖失败：$e');
    } finally {
      if (mounted) _refreshUi(() => _resourceDownloading = '');
    }
  }

  /// 下载 Mod 文件类：mrpack 走清单直链；CurseForge 先联网解析 projectID/fileID。
  /// 下载到解包目录（若尚未解包则先解包），供汉化扫描与重打包带走。
  ///
  /// [onPhaseProgress] 供一键汉化流水线把下载进度并入「补下资源」阶段
  /// （Mod 部分占该阶段的 0.5~1.0）。
  Future<void> _downloadMissingMods({
    void Function(double ratio, String detail)? onPhaseProgress,
  }) async {
    final info = _info;
    final pack = _packPath;
    if (info == null || !info.ok || pack == null) {
      widget.onWarn('请先选择有效的整合包');
      return;
    }
    _refreshUi(() {
      _resourceDownloading = 'mod';
      _cancelRequested = false;
      _modProgress = 0;
      _modStage = '正在检查 Mod 缺失…';
      _status = '正在检查 Mod 缺失…';
      _modFetchFailures.clear();
    });
    try {
      // 尚未解包时先解到工作目录。
      var root = _unpackDir;
      if (root == null || !Directory(root).existsSync()) {
        if (mounted) _refreshUi(() => _modStage = '正在解包整合包…');
        root = modpackWorkDir(
          widget.cfg.dataDir,
          info.name.isNotEmpty ? info.name : pack.split(RegExp(r'[\\/]')).last,
        );
        final (_, msg, stats) = await unpackModpackWithRetry(
          pack,
          root,
          onRetry: (attempt, error) {
            if (mounted) {
              _refreshUi(() => _modStage = '解包被占用，第 $attempt 次重试…');
            }
          },
        );
        if (stats.files == 0) {
          widget.onWarn('解包未得到任何文件：$msg');
          return;
        }
        if (!mounted) return;
        _refreshUi(() => _unpackDir = root);
      }
      _refreshResources();
      final report = _resources;
      if (report == null || !report.hasMissingMod) {
        // 完整包「包内自带」时直接走这里。必须把进度条置为完成态，
        // 否则它会一直停在「正在检查 Mod 缺失 0%」，而步骤条早已进入汉化，
        // 看起来像「一边汉化一边还在检查 Mod」的假象。
        final declared = report?.declaredModCount ?? 0;
        final finishStage = declared > 0
            ? '完成：包内自带 $declared 个 Mod，无需补下'
            : '完成：清单里的 Mod 均已在本地';
        if (mounted) {
          _refreshUi(() {
            _modProgress = 1;
            _modStage = finishStage;
            _status = finishStage;
          });
        }
        return;
      }

      final rootDir = root; // 闭包里 root 不会被提升为非空，固定一份 final 引用。
      // 新一轮补下 = 用户主动重试：清掉上一轮留下的 Key 冷却 / 失效标记，
      // 否则「稍后重跑」会一上来就撞上一次的冷却，看起来像怎么重试都没用。
      resetCurseForgeApiKeys();
      // 整批下载共用一个缓存实例：命中不查 API，成功结果逐条落盘。
      final cfCache = CfLinkCache(
        '${widget.cfg.dataDir}${Platform.pathSeparator}cf_link_cache.json',
      );
      // 可选 Mod 默认不装（PCL 同款）；用户在资源卡勾选后并入补下清单。
      final toFetch = <MissingModResource>[
        ...report.mods,
        if (_includeOptionalMods) ...report.optionalMods,
      ];
      final tasks = <NetFile>[];
      // 整批共享一个通道健康表：某条通道连续失败后，后续文件直接跳过它，
      // 不再每个文件都把镜像和原址的超时各等一遍（300 个 Mod 会等于卡死）。
      final health = ChannelHealth();
      var unresolved = 0;
      var rateLimited = 0;
      // 连续「非限流」的解析失败（镜像 30 秒超时 / 官方 API 不通）。
      // 429 有 Key 池轮换与止损，超时没有——这条计数补的就是那个缺口。
      var resolveStall = 0;
      // 同一 Mod 只记一次失败，但把原因带上（限流 / 404 / 无下载地址）。
      final failedLabels = <String>{};
      // 本地已有 Mod：除了按文件名精确比对，还按「去掉加载器段」的身份键
      // 比对，避免同一 Mod 换个命名就重复下一份（mods 里两份同 Mod 会崩）。
      final localNames = localModFileNames(rootDir);
      final localKeys = <String>{for (final n in localNames) modNameKey(n)};
      // CurseForge 只给数字 ID，被改成中文名的 jar 靠文件名完全认不出来；
      // 读一遍本地 jar 的 modId，用文件名首段（项目 slug）对一次。
      final localIds = <String>{};
      if (toFetch.any((m) => m.needsResolve) && localNames.isNotEmpty) {
        if (mounted) _refreshUi(() => _modStage = '正在核对本地 Mod（读 jar 元数据）…');
        final paths = localModJarPaths(rootDir);
        // 几百个 jar 逐个解中央目录，放 isolate 里跑，避免界面卡住。
        try {
          localIds.addAll(
            await Isolate.run(() {
              final ids = <String>{};
              for (final p in paths) {
                final id = readSelfModId(p);
                if (id.isNotEmpty) ids.add(id);
              }
              return ids;
            }),
          );
        } catch (_) {}
      }
      bool alreadyThere(String fileName) {
        final base = fileName
            .replaceAll('\\', '/')
            .split('/')
            .last
            .toLowerCase();
        if (localNames.contains(base) || localKeys.contains(modNameKey(base))) {
          return true;
        }
        // 文件名首段就是 CF 的 project slug（`jei-1.20.1-forge-...` → `jei`）。
        return localIds.contains(modNameKey(base).split('-').first);
      }

      // 先做本地判定（不联网）：已存在的跳过，带直链的直接入队，
      // 其余需要解析 CurseForge 直链的收集起来统一并发解析。
      final toResolve = <MissingModResource>[];
      for (final m in toFetch) {
        // 已存在则跳过（幂等，重复点不会重复下载）。
        final out = resolvePackModPath(rootDir, m.relativePath);
        if (alreadyThere(m.relativePath) || File(out).existsSync()) continue;
        if (m.hasUrl) {
          tasks.add(
            NetFile(
              _unifiedUrls(m.urls),
              out,
              checker: FileChecker(actualSize: m.size, hash: m.sha1),
              health: health,
            ),
          );
        } else if (m.needsResolve) {
          toResolve.add(m);
        }
      }
      // 进度分母与「其余 N 个」都按实际进入解析队列的条数算：
      // 本地已有、被跳过的条目不应被计入待解析数。
      final resolveTotal = toResolve.length;
      // 并发解析 CurseForge 直链：每个条目至少一次镜像往返，逐个 await 在
      // 300 个 Mod 的包上要几分钟。固定并发池同时查；失败条目到达止损阈值
      // 后置 aborted，池里还没开始的条目直接跳过。
      // 池内含 try/catch：任何 worker 异常都按失败写入清单，不再被静默吞掉。
      var aborted = false;
      var abortRate = false;
      var finished = 0;
      if (toResolve.isNotEmpty) {
        final poolErrors = await runPool<MissingModResource>(
          toResolve,
          (m) async {
            if (aborted) return;
            if (mounted) {
              final text = '解析直链 $finished/$resolveTotal · ${m.label}';
              onPhaseProgress?.call(
                0.5 + (finished / resolveTotal) * 0.1,
                text,
              );
              _refreshUi(() {
                _modStage = text;
                _status = text;
                _modProgress = (finished / resolveTotal) * 0.3;
              });
            }
            var failReason = '';
            CfModLink? link;
            Object? error;
            try {
              link = await resolveCfModLink(
                m.projectId,
                m.fileId,
                cache: cfCache,
                onFail: (reason) => failReason = reason,
              );
            } catch (e) {
              error = e;
            }
            finished++;
            if (link == null) {
              unresolved++;
              if (error != null) {
                resolveStall++;
                if (failedLabels.add(m.label)) {
                  _modFetchFailures.add(
                    '${m.label}（CF #${m.projectId}/${m.fileId}）｜解析异常：$error',
                  );
                }
                if (resolveStall >= 3) aborted = true;
                return;
              }
              if (failReason.contains('429')) {
                rateLimited++;
                resolveStall = 0;
              } else {
                resolveStall++;
              }
              if (failedLabels.add(m.label)) {
                var label = m.projectId > 0
                    ? '${m.label}（CF #${m.projectId}/${m.fileId}）'
                    : m.label;
                if (m.projectId > 0) {
                  try {
                    final slug = await resolveCfSlug(
                      m.projectId,
                      cache: cfCache,
                    );
                    label =
                        '$label → ${cfFilePageUrl(m.projectId, m.fileId, slug: slug)}';
                  } catch (_) {
                    // slug 只影响链接是否可点，拿不到就用搜索页兜底。
                  }
                }
                _modFetchFailures.add(
                  failReason.isEmpty ? label : '$label｜$failReason',
                );
              }
              // 提前止损：只有**整池 Key 都在限流冷却**时继续请求才是白跑。
              // 池里还有能用的 Key 就让它继续轮换——换一枚账号 Key 通常能接着跑完。
              if (rateLimited >= 3 && cfApiKeyPool.allThrottled) {
                aborted = true;
                abortRate = true;
                return;
              }
              // 通道级熔断：连续 3 个 Mod 都是「非限流」的解析失败（镜像与官方
              // 都等满了超时），继续跑只是把后面每个 Mod 的超时再重复一遍。
              // 429 由上面的 Key 池止损负责，这里只管超时/不通。
              if (resolveStall >= 3) {
                aborted = true;
              }
              return;
            }
            resolveStall = 0;
            // 解析出的真实文件名可能与占位名不同，用真实名重建目标路径；
            // 包内已自带（含只差加载器段的命名变体）就直接跳过，不重复下载。
            try {
              final realOut = resolvePackModPath(
                rootDir,
                'mods/${link.fileName}',
              );
              if (alreadyThere(link.fileName) || File(realOut).existsSync()) {
                return;
              }
              tasks.add(
                NetFile(
                  DlSources.forFile(link.url),
                  realOut,
                  checker: FileChecker(actualSize: link.size),
                  health: health,
                ),
              );
            } catch (e) {
              // 结果落地（路径/入队）异常同样记失败，不静默漏掉。
              unresolved++;
              if (failedLabels.add(m.label)) {
                _modFetchFailures.add(
                  '${m.label}（CF #${m.projectId}/${m.fileId}）｜加入下载队列异常：$e',
                );
              }
            }
          },
          concurrency: 8,
          cancel: () => aborted,
        );
        // 池兜底：worker 内部已捕获常见异常，这里防止更外层异常被静默丢弃。
        for (final e in poolErrors) {
          unresolved++;
          _modFetchFailures.add('CurseForge 直链解析异常：$e');
        }
        if (aborted) {
          final rest = resolveTotal - finished;
          if (rest > 0) {
            _modFetchFailures.add(
              abortRate
                  ? '其余 $rest 个 Mod 因 CurseForge Key 限流未解析，稍后重跑即可'
                  : '其余 $rest 个 Mod 因 CurseForge 通道连续无响应未解析，稍后重跑即可',
            );
          }
          widget.onWarn(
            abortRate
                ? (cfApiKeyPool.total > 1
                      ? 'CurseForge Key 池（${cfApiKeyPool.total} 枚）已全部限流，先停在已解析的部分。'
                            '等 1–2 分钟重跑会从断点继续；填一枚自己的 Key 可立即恢复。'
                      : 'CurseForge 直链解析连续限流（HTTP 429），先停在已解析的部分。'
                            '等 1–2 分钟重跑会从断点继续；'
                            '或在设置页填一枚自己的 Key 立即恢复。')
                : 'CurseForge 直链解析连续 3 次无响应（公益镜像与官方 API 均未返回），'
                      '已提前停止解析，避免每个 Mod 都等满超时。'
                      '稍后重跑会从断点继续。',
          );
        }
      }
      if (!mounted) return;

      if (tasks.isEmpty) {
        final msg = unresolved > 0
            ? '没有可下载的 Mod（$unresolved 个直链解析失败）'
            : '没有可下载的 Mod';
        _refreshUi(() => _status = msg);
        widget.onWarn(msg);
        return;
      }

      _refreshUi(() {
        _modStage = '正在探测下载通道…';
        _status = _modStage;
      });
      // 批次级探测：3 秒定下这一批走哪条路。探不出来的通道直接标记，
      // 后面每个文件都不再把它的超时等一遍。
      final probeUrls = <String>[];
      final seenChannels = <String>{};
      for (final f in tasks) {
        final u = f.sources.isEmpty ? '' : f.sources.first;
        if (u.isEmpty) continue;
        if (seenChannels.add(ChannelHealth.channelOf(u))) probeUrls.add(u);
      }
      if (probeUrls.isNotEmpty) {
        await health.probe(probeUrls, timeout: const Duration(seconds: 3));
      }

      _refreshUi(() {
        _modStage = '正在下载 ${tasks.length} 个 Mod…';
        _modProgress = resolveTotal > 0 ? 0.3 : 0;
        _status = _modStage;
      });
      // 登记成 PCL 式逐文件会话：下载管理页与本页内嵌卡片都能看到每个
      // Mod 一条独立进度条（含速度 / 分块 / 暂停 / 单条重试）。
      final session = await DownloadManager.instance.runNetTask(
        '整合包 Mod（${tasks.length} 个）',
        tasks,
        concurrency: 16,
        onProgress: (p) {
          final downloadPart = p.total > 0 ? p.done / p.total : 0.0;
          // 合并阶段报的是「分片 i/n」，不是字节，别拿它算百分比，
          // 否则进度条会从 100% 掉回 0。
          final stageText = p.stage == '合并'
              ? p.message
              : '下载 Mod ${p.done}/${p.total}'
                    '${health.disabledChannels.isEmpty ? '' : ' · ${health.describe()}'}';
          // 补下阶段内部：Mod 下载占 0.6~1.0。
          onPhaseProgress?.call(0.6 + downloadPart * 0.4, stageText);
          if (!mounted) return;
          _refreshUi(() {
            _modProgress =
                (resolveTotal > 0 ? 0.3 : 0) +
                downloadPart * (resolveTotal > 0 ? 0.7 : 1);
            _modStage = stageText;
            _status = _modStage;
          });
        },
        cancel: () => _cancelRequested,
        onSessionReady: (s) => _pipelineSessions.add(s),
      );
      if (!mounted) return;
      _refreshResources();
      final remain = _resources?.hasMissingMod ?? false;
      final failed = session.failedFiles;
      // 下载失败的条目记进清单，与直链解析失败一并展示；带上引擎给出的
      // 具体原因（HTTP 403 / 校验不符 / 超时），用户才知道该重试还是手动下。
      // session.failedFiles 只是数量；具体名字在 session.items 里。
      for (final item in session.items) {
        if (item.status != DownloadItemStatus.failed) continue;
        if (!failedLabels.add(item.label)) continue;
        final err = item.error.trim();
        _modFetchFailures.add(err.isEmpty ? item.label : '${item.label}｜$err');
      }
      _refreshUi(() {
        _modProgress = 1;
        _modStage =
            '完成：成功 ${tasks.length - failed}/${tasks.length}'
            '${unresolved > 0 ? '，$unresolved 个直链解析失败' : ''}'
            '${remain ? '（仍有缺失，可重试）' : ''}';
        _status = 'Mod 下载完成：$_modStage';
      });
      widget.onLog(
        'Mod 下载完成：成功 ${tasks.length - failed}/${tasks.length}，'
        '失败 $failed，解析失败 $unresolved',
      );
      if (_modFetchFailures.isNotEmpty) {
        // SnackBar 只列名称（原因在资源卡的失败清单里完整展示），避免超长提示。
        final names = _modFetchFailures
            .map((e) => e.split('｜').first)
            .take(10)
            .join('、');
        widget.onWarn(
          '以下 ${_modFetchFailures.length} 个 Mod 未补下（重跑一键汉化会重试）：'
          '$names${_modFetchFailures.length > 10 ? ' 等' : ''}',
        );
      }
    } catch (e) {
      if (!mounted) return;
      widget.onWarn('下载 Mod 失败：$e');
      _refreshUi(() => _status = '下载 Mod 失败：$e');
    } finally {
      if (mounted) _refreshUi(() => _resourceDownloading = '');
    }
  }
}
