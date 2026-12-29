part of 'modpack_tab.dart';

extension _ModpackPipeline on _ModpackTabState {
  /// 设置当前流水线阶段 + 该步子进度（0~1），同步驱动总进度条与步骤条。
  void _setPipelinePhase(PackPipelinePhase phase, double ratio, String detail) {
    if (!mounted) return;
    _refreshUi(() {
      _pipelinePhase = phase;
      _pipelineDetail = detail;
      _phaseProgress[phase] = ratio.clamp(0.0, 1.0);
      _pipelineProgress = packPhaseToOverall(phase, ratio);
    });
  }

  /// 打包前检查目标卷剩余空间；不够时把「还差多少」直接写进状态与日志。
  ///
  /// 只在能探测到时判定（[freeBytesAvailable] 返回 null 一律放行），
  /// 避免因为查不到空间把功能锁死。返回 false 表示调用方应放弃本次打包。
  Future<bool> _checkSpaceForPack(String workDir, String outPath) async {
    final parent = File(outPath).parent.path;
    final free = freeBytesAvailable(parent);
    if (free == null) return true;
    // 让出一帧：下面的同步遍历在几百 MB 的包上要几百毫秒，
    // 先让 UI 把「正在检查空间」画出来，才不会看着像卡住。
    if (mounted) _refreshUi(() => _pipelineDetail = '正在检查磁盘剩余空间…');
    await Future<void>.delayed(Duration.zero);
    final srcBytes = dirSizeBytes(workDir);
    final need = estimatePackNeedBytes(srcBytes);
    if (hasEnoughDiskSpace(freeBytes: free, needBytes: need)) {
      widget.onLog('空间预检通过：需要约 ${formatBytes(need)}，剩余 ${formatBytes(free)}');
      return true;
    }
    final msg =
        '磁盘空间不足：打包约需 ${formatBytes(need)}，'
        '$parent 所在盘仅剩 ${formatBytes(free)}。'
        '请清理空间后重试（可用下方「清理解包缓存」腾出几十 GB）。';
    if (mounted) _refreshUi(() => _status = msg);
    widget.onWarn(msg);
    widget.onLog('空间预检未通过：$outPath need=$need free=$free');
    return false;
  }

  /// 清理 `modpack_work/` 下除当前包以外的解包缓存。
  ///
  /// 保留当前目录：它可能刚补下完、正等着「继续汉化」，删了就白下几百个 Mod。
  /// 其它包的解包目录只是压缩中间态，删掉不影响已生成的汉化包 / 完整包。
  Future<void> _cleanWorkCache() async {
    final base = '${widget.cfg.dataDir}${Platform.pathSeparator}modpack_work';
    final root = Directory(base);
    if (!root.existsSync()) {
      widget.onWarn('没有解包缓存可清理');
      return;
    }
    final keep = _unpackDir?.toLowerCase();
    final targets = <({Directory dir, int bytes})>[];
    var total = 0;
    try {
      for (final e in root.listSync()) {
        if (e is! Directory) continue;
        if (keep != null && e.path.toLowerCase() == keep) continue;
        final size = dirSizeBytes(e.path);
        targets.add((dir: e, bytes: size));
        total += size;
      }
    } catch (e) {
      widget.onWarn('统计解包缓存失败：$e');
      return;
    }
    if (targets.isEmpty) {
      widget.onWarn(
        '没有可清理的解包缓存'
        '${keep != null ? '（当前包的目录已保留）' : ''}',
      );
      return;
    }
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('清理解包缓存'),
        content: Text(
          '将删除 ${targets.length} 个解包目录，约 ${formatBytes(total)}。\n\n'
          '只删中间态文件，已生成的汉化包与完整包不受影响；'
          '${keep != null ? '当前正在用的包已跳过。' : ''}',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    var freed = 0;
    var failed = 0;
    for (final t in targets) {
      // 删除要复查：安全软件的文档保护会让 deleteSync 静默成功但文件仍在，
      // 不校验就会报「已释放 N GB」而磁盘毫无变化。
      final outcome = deleteTreeVerified(t.dir.path);
      if (outcome == DeleteOutcome.blocked) {
        failed++;
      } else {
        freed += t.bytes;
      }
    }
    widget.onLog(
      '解包缓存清理完成：删除 ${targets.length - failed} 个目录，'
      '释放约 ${formatBytes(freed)}'
      '${failed > 0 ? '，$failed 个被系统拦截未删（请关闭安全软件的文件保护后重试）' : ''}',
    );
    if (mounted) {
      _refreshUi(() {
        _status =
            '已清理解包缓存，释放约 ${formatBytes(freed)}'
            '${failed > 0 ? '（$failed 个被系统拦截）' : ''}';
      });
      if (failed > 0) {
        widget.onWarn(
          '有 $failed 个解包目录无法删除：删除请求被系统静默拦截，'
          '通常是安全软件的文档保护所致。已改名隔离，重启后可手动清理。',
        );
      }
    }
  }

  /// 把当前工作目录（已按清单补齐）另存为「完整包」zip。
  ///
  /// 两个用途：
  /// 1. 用户点「补充为完整包」：生成可直接导入、无需再联网下载的包；
  /// 2. 汉化 / 重打包失败时自动留存（[fromFailure]）：下次直接选这个包重跑，
  ///    不必再下一遍几百个 Mod。
  ///
  /// [force] 为 false 时，磁盘上的完整包若不比工作目录旧就直接复用，省一次
  /// GB 级压缩；[fromFailure] 的包会在汉化成功后按「只留汉化包」清掉。
  ///
  /// [outPath] 用于指定非默认落盘位置（失败留存时避免覆盖用户主动生成的包）。
  Future<String?> _saveCompletePack(
    String root, {
    bool force = false,
    bool fromFailure = false,
    String? outPath,
  }) async {
    final pack = _packPath;
    if (pack == null) return null;
    final out =
        outPath ??
        modpackCompletePackOutputPath(pack, fallbackDir: widget.cfg.dataDir);
    if (!force && isCompletePackUpToDate(out, root)) {
      if (mounted) {
        _refreshUi(() {
          _completePackPath = out;
          // 复用已存在的包时不动来源标记：它可能是用户主动生成的，
          // 标成「失败留存」会导致下次汉化成功时把它删掉。
        });
      }
      widget.onLog('完整包已是最新，跳过重新打包：$out');
      return out;
    }
    _setPipelinePhase(PackPipelinePhase.repack, 0, '正在保存完整包…');
    // 先查空间再压：GB 级包压到一半才失败，等于让用户白等几分钟。
    if (!await _checkSpaceForPack(root, out)) return null;
    widget.onLog('保存完整包：$root → $out');
    final (path, msg) = await packModpack(
      root,
      out,
      kind: 'zip',
      progressCb: (done, total, phase) {
        _setPipelinePhase(
          PackPipelinePhase.repack,
          total > 0 ? done / total : 0.05,
          '完整包 $phase $done/$total',
        );
      },
    );
    if (path == null) {
      widget.onWarn('完整包保存失败：$msg');
      return null;
    }
    if (mounted) {
      _refreshUi(() {
        _completePackPath = path;
        _completePackFromFailure = fromFailure;
        _pipelineProgress = 1;
      });
    }
    widget.onLog('完整包已保存：$path');
    return path;
  }

  /// 汉化 / 重打包失败时留存完整包，让已下好的 Mod 不白费。
  ///
  /// 用户主动取消时不打包——那是明确要停，不宜再压几分钟 GB 级包。
  /// 若用户在本次会话已主动生成过完整包，则另存一份「_补下留存」而不是覆盖它：
  /// 覆盖后一旦下次汉化成功，按「只留汉化包」会把他的产物一起删掉。
  Future<void> _saveCompletePackOnFailure(String? root) async {
    if (_cancelRequested) return;
    if (root == null || !isUnpackedWorkDir(root)) return;
    if (!mounted) return;
    _refreshUi(() {
      _pipelineDetail = '正在留存完整包，下次拖进整合包框即可复用…';
      _status = '正在保存完整包（下次不必重新下载）…';
    });
    final pack = _packPath;
    String? outOverride;
    if (pack != null) {
      final base = modpackCompletePackOutputPath(
        pack,
        fallbackDir: widget.cfg.dataDir,
      );
      outOverride = completePackRetentionPath(
        defaultPath: base,
        currentIsRetention: _completePackFromFailure,
        currentPath: _completePackPath,
      );
    }
    await _saveCompletePack(
      root,
      force: true,
      fromFailure: true,
      outPath: outOverride,
    );
  }

  /// 汉化成功后清掉「失败时留存」的完整包，做到成功只留汉化包。
  ///
  /// 只删自己自动留的那份；用户主动点按钮生成的完整包不动。
  Future<void> _dropFailureCompletePack() async {
    if (!_completePackFromFailure) return;
    final p = _completePackPath;
    if (p == null) return;
    try {
      final f = File(p);
      if (f.existsSync()) {
        final outcome = deleteFileVerified(p);
        if (outcome == DeleteOutcome.blocked) {
          widget.onWarn('完整包删除被系统拦截（文件仍在）：$p');
          return;
        }
      }
      widget.onLog('汉化成功，已清掉失败时留存的完整包：$p');
    } catch (e) {
      widget.onLog('完整包清理失败（可手动删除）：$p · $e');
    }
    if (mounted) {
      _refreshUi(() {
        _completePackPath = null;
        _completePackFromFailure = false;
      });
    }
  }

  /// 放入整合包后点一次，全自动走完 ① 解包 → ② 汉化 → ③ 重打包。
  ///
  /// 三个步骤各自有独立进度区间（见 modpack_pipeline_steps.dart），界面上
  /// 逐步显示「等待 / 进行中 / 完成 / 失败」，不再只有一个笼统百分比。
  /// 解包输出目录、重打包保存路径都不再弹窗；最终产物直接落到
  /// 「安装整合包」要用的位置。任一步失败都会停在本步并标红该步骤。
  Future<void> _oneClickPipeline({
    bool fetchOnly = false,
    bool resumeLocalize = false,
    bool buildCompleteOnly = false,
  }) async {
    // 同步重入守卫：完整包解包耗时长，UI 来不及重建禁用按钮，重复点击会
    // 并发跑两条流水线写同一工作目录，导致状态错乱甚至白屏闪退。
    // 这里在入口立即置位，先于任何 setState / await，确保只跑一条。
    if (_pipelineRunning) return;
    final pack = _packPath;
    final info = _info;
    if (pack == null || info == null || !info.ok) {
      widget.onWarn('请先选择有效的整合包文件（.mrpack / .zip / 目录）');
      return;
    }
    // 从「待汉化」续跑：必须有已补下的工作目录，跳过解包与补下。
    if (resumeLocalize &&
        (_unpackDir == null || !Directory(_unpackDir!).existsSync())) {
      widget.onWarn('没有可复用的工作目录，请先执行补下');
      return;
    }
    _refreshUi(() {
      _pipelineRunning = true;
      _pipelineProgress = 0;
      _pipelinePhase = resumeLocalize
          ? PackPipelinePhase.localize
          : PackPipelinePhase.unpack;
      _pipelineDetail = resumeLocalize ? '复用已补下目录…' : '准备解包…';
      _pipelineFailed = false;
      _phaseProgress.clear();
      _repackedPackPath = null;
      _cancelRequested = false;
      _pipelineSessions.clear();
      _fetchDoneAwaitingLocalize = false;
      _bundleMode = buildCompleteOnly;
      _status = buildCompleteOnly
          ? '正在按配置补充完整包…'
          : fetchOnly
          ? '仅补下中…'
          : '一键汉化中…';
      // 每次开跑都清空翻译进度，避免上一轮的手册条残留。
      _translateModProgress = null;
      _modBatchProgressSeen = false;
      _translateModStage = '';
      _translateManualProgress = null;
      _translateManualStage = '';
      _manualBookCount = 0;
      _manualFtbFiles = 0;
      _manualBqFiles = 0;
      _manualShaders = 0;
      _manualScripts = 0;
      _manualPlugins = 0;
      _manualTextCount = 0;
    });
    final String root;
    // 解包成功后即为有效工作目录；失败路径（含 catch）据此决定要不要留存完整包。
    String? rootForBundle;
    var fetchNote = '';
    try {
      if (resumeLocalize) {
        // 续跑：直接用已补下的工作目录，不删、不解压、不重新下载。
        root = _unpackDir!;
        rootForBundle = root;
        // 标记补下/解包两步已完成，让步骤条显示正确状态。
        _setPipelinePhase(PackPipelinePhase.unpack, 1, '复用已补下目录');
        _setPipelinePhase(PackPipelinePhase.fetch, 1, '补下已完成（复用）');
        if (mounted) _refreshUi(() => _unpackDir = root);
        _refreshResources();
      } else {
        final workDir = modpackWorkDir(
          widget.cfg.dataDir,
          info.name.isNotEmpty ? info.name : pack.split(RegExp(r'[\\/]')).last,
        );
        // 「仅补下」是增量语义：本会话已经为这个包解包过，就直接复用工作目录，
        // 只补缺的依赖与 Mod。旧实现不区分 fetchOnly，一律先 deleteSync 整个
        // 工作目录再重解包，会把上一轮已下好的几百个 jar 连同进度一起删掉重下，
        // 与按钮文案「补下」正好相反（也违背了旁边「重跑会跳过已存在文件」的说明）。
        final reuseForFetch = canReuseWorkDirForFetch(
          // 「补充为完整包」同样是增量：已解包就直接补缺，不重新解压。
          fetchOnly: fetchOnly || buildCompleteOnly,
          unpackDir: _unpackDir,
        );
        if (reuseForFetch) {
          root = _unpackDir!;
          _setPipelinePhase(PackPipelinePhase.unpack, 1, '复用已解包目录，跳过重新解包');
          widget.onLog('复用已解包目录 $root，只补缺失文件');
        } else {
          root = workDir;
          // 重复汉化同一包时先清空旧产物，避免上次残留的 jar 混进来。
          // 清不掉就别继续：残留文件会被打进新包，必须让用户知道。
          final cleared = deleteTreeVerified(root);
          if (cleared == DeleteOutcome.blocked) {
            widget.onWarn(
              '上一轮的解包目录删不掉（删除被系统静默拦截）：$root\n'
              '请关闭安全软件的文件保护，或手动删除该目录后重试。',
            );
            if (mounted) {
              _refreshUi(() {
                _pipelineFailed = true;
                _pipelinePhase = PackPipelinePhase.unpack;
                _pipelineDetail = '解包目录无法清理';
                _status = '解包目录无法清理，已停止：$root';
              });
            }
            return;
          }
          // 解包放到后台 isolate：1~2 GB 完整包同步解压会卡死主线程，
          // 表现为点击后长时间无响应、按钮来不及禁用被重复点 → 白屏闪退。
          // isolate 无法实时回传逐文件进度，改为阶段式提示，完成后一次性刷新。
          _setPipelinePhase(PackPipelinePhase.unpack, 0.05, '正在后台解包整合包…');
          final (_, msg, stats) = await unpackModpackWithRetry(
            pack,
            root,
            onRetry: (attempt, error) {
              if (mounted) {
                _setPipelinePhase(
                  PackPipelinePhase.unpack,
                  0.05,
                  '解包被占用，第 $attempt 次重试…',
                );
              }
            },
          );
          if (!File('$root${Platform.pathSeparator}mods').existsSync() &&
              !Directory('$root${Platform.pathSeparator}mods').existsSync()) {
            // 允许 mod 散在根目录（部分自制 zip），交由扫描器递归判断；
            // 只有完全解不出文件时才判定失败。
            if (stats.files == 0) {
              widget.onWarn('解包未得到任何文件：$msg');
              if (mounted) _refreshUi(() => _status = '解包失败：$msg');
              return;
            }
          }
          if (!mounted) return;
          _setPipelinePhase(
            PackPipelinePhase.unpack,
            1,
            '解包完成，共 ${stats.files} 个文件',
          );
        }
        if (!mounted) return;
        // 先登记解包目录，再重算缺失资源：这样资源判定走已解包的目录，
        // 不会再为「未解包完整包」同步读一遍 1~2 GB 的 zip 中央目录。
        _refreshUi(() => _unpackDir = root);
        rootForBundle = root;
        _refreshResources();

        // ② PCL 式自动补下：解包后立即下载必要依赖与缺失 Mod，点击即执行。
        //    两批下载分别登记到「下载管理」会话，本页内嵌逐文件进度条可实时查看。
        _setPipelinePhase(PackPipelinePhase.fetch, 0, '正在检查缺失资源…');
        final report = _resources;
        if (report != null && report.hasAnyMissing) {
          final dep = report.hasMissingDependency
              ? '必要依赖 ${report.missingDependencies.length} 项'
              : '';
          final mod = report.hasMissingMod ? 'Mod ${report.mods.length} 个' : '';
          final parts = [dep, mod].where((s) => s.isNotEmpty).join('、');
          _setPipelinePhase(PackPipelinePhase.fetch, 0.02, '待补下：$parts');
          widget.onLog('一键汉化自动补下：$parts');
        }

        // ②-a 必要依赖（Minecraft + 加载器）：装进玩家选的实例/游戏目录。
        if (_mcDir.trim().isEmpty) {
          // 未设目录时退回当前实例/游戏根，保证一键流程不中断。
          _mcDir = _defaultWorkDir();
          _mcCtl.text = _mcDir;
          _refreshResources();
        }
        _setPipelinePhase(PackPipelinePhase.fetch, 0.05, '检查必要依赖…');
        await _downloadDependencies(
          onPhaseProgress: (ratio, detail) => _setPipelinePhase(
            PackPipelinePhase.fetch,
            ratio.clamp(0.0, 0.5),
            detail,
          ),
        );
        if (!mounted) return;
        if (_cancelRequested) {
          _setPipelinePhase(PackPipelinePhase.fetch, 0, '已取消补下');
          return;
        }
        // 依赖已齐时会早退、没有进度回调，这里显式推进到中点避免阶段条跳变。
        _setPipelinePhase(PackPipelinePhase.fetch, 0.5, '必要依赖就绪');

        // ②-b 缺失 Mod：下载到解包目录，汉化扫描与重打包都会带走。
        _setPipelinePhase(PackPipelinePhase.fetch, 0.5, '检查缺失 Mod…');
        await _downloadMissingMods(
          onPhaseProgress: (ratio, detail) => _setPipelinePhase(
            PackPipelinePhase.fetch,
            ratio.clamp(0.5, 1.0),
            detail,
          ),
        );
        if (!mounted) return;
        _setPipelinePhase(PackPipelinePhase.fetch, 1, '补下完成');
        final after = _resources;
        if (after != null && after.hasAnyMissing) {
          fetchNote = '（部分资源仍缺，下次一键汉化会继续补下）';
        }

        // 「按配置补充成完整包」：补下结束就打包落盘，不翻译、不出汉化包。
        if (buildCompleteOnly) {
          final out = await _saveCompletePack(root, force: true);
          if (!mounted) return;
          final stillMissing = after == null
              ? 0
              : after.missingDependencies.length + after.mods.length;
          _refreshUi(() {
            _pipelineFailed = out == null;
            if (out != null) {
              _pipelineProgress = 1;
              // 目录已按配置补齐，可随时接着汉化，复用同一份文件。
              _fetchDoneAwaitingLocalize = true;
            }
            _status = out == null
                ? '完整包保存失败，详见日志'
                : '完整包已保存：$out'
                      '${stillMissing > 0 ? '（仍缺 $stillMissing 项，可再点一次补齐）' : '（含全部 Mod 与配置，可直接导入启动器）'}';
          });
          return;
        }

        // 「仅补下」模式：停在这里，保留工作目录供后续单独汉化复用。
        if (fetchOnly) {
          // 仍有缺口时不能只报「已完成」：否则用户以为补下成功，直接继续汉化
          // 会把缺 Mod 的包打包出去。数字明确写进状态行，失败清单本来也会列。
          final stillMissing = after == null
              ? 0
              : after.missingDependencies.length + after.mods.length;
          _refreshUi(() {
            _fetchDoneAwaitingLocalize = true;
            _status =
                '仅补下结束：${after?.localModCount ?? 0} 个 Mod 已就绪'
                '${stillMissing > 0 ? '，仍缺 $stillMissing 项（可重试补下）' : '，资源已齐'}；'
                '点「继续汉化」复用此目录，不会重新下载';
          });
          _setPipelinePhase(PackPipelinePhase.fetch, 1, '仅补下完成，待汉化');
          return;
        }
      }

      // ③ 扫描 + 翻译 + 内置汉化包。
      if (!mounted) return;
      // 补下阶段已结束，收起「资源下载进度」卡片，避免它与下面新出现的
      // 「翻译进度」两条并列条并存，造成「一边汉化一边还在检查 Mod」的误读。
      _refreshUi(() {
        _depProgress = null;
        _modProgress = null;
        _resourceDownloading = '';
      });
      _setPipelinePhase(PackPipelinePhase.localize, 0, '正在扫描 Mod 与手册…');
      final result = await runModpackOneClickLocalize(
        cfg: widget.cfg,
        unpackDir: root,
        gameVersion: info.mcVersion,
        onLog: widget.onLog,
        onStage: (stage) {
          if (!mounted) return;
          // 阶段留痕：万一进程被系统杀掉（大包重打包内存峰值高），日志能
          // 直接指出死在哪个阶段，而不是只有一条「上次启动器就绪」。
          widget.onLog('一键汉化阶段：${modpackLocalizeStageLabel(stage)}');
          // 阶段切换时保留已走过的子进度，只推进到该阶段的起点。
          final start = switch (stage) {
            ModpackLocalizeStage.scanning => 0.0,
            ModpackLocalizeStage.translating => 0.1,
            ModpackLocalizeStage.exporting => 0.9,
            ModpackLocalizeStage.done => 1.0,
          };
          _setPipelinePhase(
            PackPipelinePhase.localize,
            start,
            modpackLocalizeStageLabel(stage),
          );
        },
        onManualScan: (summary) {
          if (!mounted) return;
          _refreshUi(() {
            _manualBookCount = summary.books;
            _manualFtbFiles = summary.ftbFiles;
            _manualBqFiles = summary.bqFiles;
            _manualShaders = summary.shaders;
            _manualScripts = summary.scripts;
            _manualPlugins = summary.pluginJars;
            _manualTextCount = summary.texts;
            _translateManualProgress = 0;
            _translateManualStage = '待译 ${summary.texts} 条';
          });
          widget.onLog(
            '扫描到手册类：${summary.label} · '
            '待译 ${summary.texts} 条',
          );
        },
        onModBatchProgress: (done, total) {
          if (!mounted) return;
          _modBatchProgressSeen = true;
          final p = total <= 0 ? 0.0 : (done / total).clamp(0.0, 1.0);
          _refreshUi(() {
            // 批次阶段占 Mod 卡片 0~90%，留给后面的逐条结算收口到 100%。
            _translateModProgress = p * 0.9;
            _translateModStage = total > 0
                ? 'Mod 翻译批次 $done/$total'
                : '正在翻译 Mod…';
          });
          _setPipelinePhase(
            PackPipelinePhase.localize,
            0.1 + p * 0.45,
            total > 0 ? 'Mod 翻译 $done/$total' : '正在翻译 Mod…',
          );
        },
        onProgress: (done, total) {
          if (!mounted) return;
          final modP = total <= 0 ? 0.0 : (done / total).clamp(0.0, 1.0);
          // 有批次进度时接在 90%/55% 之后继续走，避免进度条从 100% 掉回 0%。
          final cardP = _modBatchProgressSeen ? 0.9 + modP * 0.1 : modP;
          final ratio = _modBatchProgressSeen
              ? 0.55 + modP * 0.1
              : 0.1 + modP * 0.55;
          _refreshUi(() {
            _translateModProgress = cardP;
            _translateModStage = total > 0 ? '翻译进度 $done/$total' : '正在翻译 Mod…';
          });
          _setPipelinePhase(
            PackPipelinePhase.localize,
            ratio,
            total > 0 ? 'Mod 翻译 $done/$total' : '正在翻译 Mod…',
          );
        },
        onManualProgress: (done, total) {
          if (!mounted) return;
          final p = total <= 0 ? 0.0 : (done / total).clamp(0.0, 1.0);
          _refreshUi(() {
            _translateManualProgress = p;
            _translateManualStage = total > 0
                ? '手册类进度 $done/$total'
                : '正在翻译手册类…';
          });
          _setPipelinePhase(
            PackPipelinePhase.localize,
            0.65 + p * 0.25,
            total > 0 ? '手册类翻译 $done/$total' : '正在翻译手册类…',
          );
        },
        onHardcodedProgress: (done, total, name) {
          if (!mounted) return;
          final p = total <= 0 ? 0.0 : (done / total).clamp(0.0, 1.0);
          _setPipelinePhase(
            PackPipelinePhase.localize,
            0.9 + p * 0.09,
            total > 0 ? '模组元数据写回 $done/$total' : '正在写回模组元数据…',
          );
        },
      );
      if (!mounted) return;
      if (!result.ok) {
        // 汉化失败不等于下载白做：先把补齐的工作目录留存成完整包，
        // 下次直接选它重跑，无需再下几百个 Mod。
        final failedPhase = _pipelinePhase;
        await _saveCompletePackOnFailure(rootForBundle);
        if (!mounted) return;
        _refreshUi(() {
          _pipelineFailed = true;
          // 留存动作会把阶段推到 repack，这里还原成真正失败的阶段。
          _pipelinePhase = failedPhase;
          _pipelineDetail = result.error ?? '汉化失败';
          _status =
              '一键汉化失败：${result.error}'
              '${_completePackPath != null ? '（已留存完整包，下次把它拖进整合包框即可跳过重下）' : ''}';
        });
        widget.onWarn('一键汉化失败：${result.error}');
        return;
      }
      // 未被汉化 / 保留原文 / 签名 jar 跳过写回等提示可能一次出现几十上百条：
      // 成功后只逐条写进运行日志，不再调用 onWarn 逐条弹 Toast 刷屏。
      for (final w in result.warnings) {
        widget.onLog('⚠ $w');
      }
      _setPipelinePhase(
        PackPipelinePhase.localize,
        1,
        '汉化完成：${result.modCount} 个 Mod，新译 ${result.appliedKeys} 条',
      );

      // ④ 自动重打包到默认路径（不弹窗），产物直接供安装使用。
      final out = modpackLocalizedOutputPath(pack, info.kind);
      final cf = info.kind == ModpackKind.curseforge;
      _setPipelinePhase(PackPipelinePhase.repack, 0, '正在重打包…');
      widget.onLog('开始重打包：$root → $out');
      // 空间不够就别开压：走常规失败分支，已补齐的工作目录仍会尝试留存。
      if (!await _checkSpaceForPack(root, out)) {
        final failedPhase = _pipelinePhase;
        await _saveCompletePackOnFailure(rootForBundle);
        if (!mounted) return;
        _refreshUi(() {
          _pipelineFailed = true;
          _pipelinePhase = failedPhase;
          _pipelineDetail = '磁盘空间不足，已停止重打包';
          _status =
              '重打包未执行：磁盘空间不足'
              '${_completePackPath != null ? '（已留存完整包，下次把它拖进整合包框即可跳过重下）' : ''}';
        });
        return;
      }
      final (packedPath, msg) = await packModpack(
        root,
        out,
        // CF 包按 CF 规范走 overrides/（第三方启动器只认这个目录）；
        // mrpack 按 Modrinth 规范走 overrides/；其余（自建包 / 完整包）
        // 保持扁平根目录。
        kind: cf
            ? 'curseforge'
            : (info.kind == ModpackKind.mrpack ? 'mrpack' : 'zip'),
        index: info.index,
        // CF 清单裁剪用：projectID:fileID → 真实文件名。
        // 清单里的 files[] 指向 CDN 原版 Mod，而 overrides/mods/ 里是同名
        // 汉化版 jar；不裁剪的话第三方会下载原版覆盖汉化（PCL 尤其如此）。
        cfFileNames: cf
            ? CfLinkCache(
                '${widget.cfg.dataDir}${Platform.pathSeparator}cf_link_cache.json',
              ).knownFileNames()
            : const {},
        progressCb: (done, total, phase) {
          if (phase == '收集文件') {
            widget.onLog('重打包文件数：$total（流式压缩，内存不随包体增长）');
          }
          _setPipelinePhase(
            PackPipelinePhase.repack,
            total > 0 ? done / total : 0.05,
            total > 0 ? '$phase $done/$total 个文件' : phase,
          );
        },
      );
      if (!mounted) return;
      if (packedPath == null) {
        // 重打包失败：工作目录是完整的（含译文），留存完整包同样能省掉重下。
        await _saveCompletePackOnFailure(rootForBundle);
        if (!mounted) return;
        _refreshUi(() {
          _pipelineFailed = true;
          _pipelineDetail = msg;
          _status = '重打包失败：$msg';
        });
        widget.onWarn('重打包失败：$msg');
        return;
      }
      _setPipelinePhase(PackPipelinePhase.repack, 1, '重打包完成');
      _refreshUi(() {
        _pipelineProgress = 1;
        _repackedPackPath = packedPath;
        final questFiles = result.manualFtbFiles + result.manualBqFiles;
        final shaderNote = result.manualShaders > 0
            ? ' / 光影 ${result.manualShaders} 个'
            : '';
        final scriptNote = result.manualScriptFiles > 0
            ? ' / 脚本 ${result.manualScriptFiles} 个'
            : '';
        final manualNote =
            result.manualBooks > 0 ||
                questFiles > 0 ||
                result.manualShaders > 0 ||
                result.manualScriptFiles > 0
            ? '，手册 ${result.manualBooks} 本 / 任务书 $questFiles 份'
                  '$shaderNote$scriptNote'
            : '';
        final metaNote = result.hardcodedTexts > 0
            ? '，模组元数据 ${result.hardcodedJars} 个包 / ${result.hardcodedTexts} 处'
            : '';
        final skippedNote = result.hardcodedSkipped > 0
            ? '，${result.hardcodedSkipped} 个 jar 带签名已跳过元数据写回'
            : '';
        _status =
            '$fetchNote一键汉化并打包完成：${result.modCount} 个 Mod'
            '$manualNote$metaNote$skippedNote，新译 ${result.appliedKeys} 条 · $packedPath';
      });
      widget.onLog(
        '整合包一键汉化流水线完成：${result.modCount} mods，'
        '手册 ${result.manualBooks} 本 / 任务书 '
        '${result.manualFtbFiles + result.manualBqFiles} 份'
        '（FTB ${result.manualFtbFiles} · BQ ${result.manualBqFiles}）'
        '${result.manualShaders > 0 ? ' / 光影 ${result.manualShaders} 个' : ''}'
        '${result.manualScriptFiles > 0 ? ' / 脚本 ${result.manualScriptFiles} 个' : ''}，'
        '模组元数据 ${result.hardcodedJars} 个包 / ${result.hardcodedTexts} 处'
        '${result.hardcodedSkipped > 0 ? '（另有 ${result.hardcodedSkipped} 个带签名 jar 已跳过）' : ''}，'
        '新译 ${result.appliedKeys}，产物 $packedPath',
      );
      // 成功只留汉化包：把之前失败时自动留存的完整包清掉（用户手动生成的不动）。
      await _dropFailureCompletePack();
    } catch (e) {
      await _saveCompletePackOnFailure(rootForBundle);
      if (!mounted) return;
      _refreshUi(() {
        _pipelineFailed = true;
        _pipelineDetail = '$e';
        _status =
            '一键汉化失败：$e'
            '${_completePackPath != null ? '（已留存完整包，下次把它拖进整合包框即可跳过重下）' : ''}';
      });
      widget.onWarn('一键汉化失败：$e');
    } finally {
      if (mounted) _refreshUi(() => _pipelineRunning = false);
    }
  }
}
