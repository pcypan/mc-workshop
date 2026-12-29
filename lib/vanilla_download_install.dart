// ignore_for_file: invalid_use_of_protected_member
part of 'vanilla_download_tab.dart';

extension _VanillaDownloadTabInstall on _VanillaDownloadTabState {
  /// 安装原版。[thenLoader] 非空时，装完原版自动接着装该加载器
  /// （PCL「开始下载」= 原版 + 已选加载器一次做完）。
  Future<void> _install(RemoteVersion v, {ModLoaderKind? thenLoader}) async {
    if (_busy) return;
    var dir = _mcDir;
    // 目标目录不存在则在这里创建，避免 installVanilla 写到意外位置。
    try {
      Directory(dir).createSync(recursive: true);
    } catch (e) {
      // 默认落在软件安装目录；装在 Program Files 之类不可写位置时，
      // 退回数据目录（.minecraft），别让安装直接报错。
      final install = AppConfig.appInstallDir();
      final fallback =
          '${widget.cfg.dataDir}${Platform.pathSeparator}.minecraft';
      if (install.isEmpty || dir != install) {
        widget.onWarn('无法创建游戏目录 $dir：$e');
        return;
      }
      try {
        Directory(fallback).createSync(recursive: true);
      } catch (e2) {
        widget.onWarn('无法创建游戏目录 $fallback：$e2');
        return;
      }
      widget.onWarn('软件安装目录不可写，原版改为安装到 $fallback');
      dir = fallback;
      _store.vanillaInstallDir = fallback;
      _store.save();
    }
    setState(() {
      _busy = true;
      _cancelRequested = false;
      _progress = null;
      _status = '正在安装 ${v.id}…';
    });
    widget.onLog('开始安装原版 ${v.id} → $dir');
    final tracker = DownloadManager.instance.startStaged(
      '安装原版 ${v.id}',
      stages: const ['版本描述', 'client.jar', '库', '资源'],
    );
    _activeSession = tracker.session;
    try {
      await installVanilla(
        dir,
        v,
        _source,
        cancel: () => _cancelRequested || tracker.cancelled,
        gate: tracker.gate.gate,
        onProgress: (p) {
          tracker.report(p);
          if (!mounted) return;
          setState(() {
            _progress = p;
            _status = '${p.stage}：${p.message}';
          });
        },
      );
      tracker.finish();
      if (!mounted) return;
      setState(() {
        _status = '已安装 ${v.id}，已加入版本管理';
        _progress = null;
      });
      widget.onLog('原版 ${v.id} 安装完成');
      _notifyInstalled(dir, v.id);
      if (thenLoader != null && mounted) {
        await _installLoader(v.id, thenLoader);
      }
    } on DownloadCancelledError {
      tracker.fail('已取消');
      if (!mounted) return;
      setState(() {
        _status = '已取消安装 ${v.id}';
        _progress = null;
      });
      widget.onLog('取消安装 ${v.id}');
    } catch (e) {
      tracker.fail(e);
      if (!mounted) return;
      setState(() {
        _status = '安装失败：$e';
        _progress = null;
      });
      widget.onWarn('安装原版 ${v.id} 失败：$e');
    } finally {
      _activeSession = null;
      if (mounted) setState(() => _busy = false);
    }
  }

  /// OptiFine 官方不提供稳定直链，走「官网下载 installer → 本机选文件」：
  /// 用与 Forge 安装器相同的 --installClient 静默参数安装到当前游戏目录。
  Future<void> _installOptiFine() async {
    final mc = _picked?.id ?? '';
    if (mc.isEmpty) {
      widget.onWarn('先选一个 MC 版本');
      return;
    }
    final picked = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['jar'],
      dialogTitle: '选择从 optifine.net 下载的 OptiFine installer',
    );
    final installer = picked?.files.singleOrNull?.path;
    if (installer == null) return;
    final javas = await findJavaRuntimes(minecraftDir: _mcDir);
    if (javas.isEmpty) {
      widget.onWarn('未找到 Java，OptiFine 安装需要 Java 8+');
      return;
    }
    final java = javas.firstWhere(
      (j) => j.major >= 17,
      orElse: () => javas.first,
    );
    if (!mounted) return;
    setState(() {
      _loaderBusy = true;
      _status = '正在运行 OptiFine 安装器…';
    });
    try {
      final p = await Process.start(java.path, [
        '-jar',
        installer,
        '--installClient',
        _mcDir,
      ], workingDirectory: _mcDir);
      // 不读输出会撑满管道缓冲区导致安装器卡死；这里直接排空。
      final outDone = p.stdout.drain<void>();
      final errDone = p.stderr.drain<void>();
      final code = await p.exitCode;
      await Future.wait([outDone, errDone]);
      if (code != 0) throw Exception('安装器退出码 $code');
      if (!mounted) return;
      widget.onLog('OptiFine 安装完成（MC $mc）');
      _notifyInstalled(_mcDir, '');
    } catch (e) {
      widget.onWarn('安装 OptiFine 失败：$e');
      if (mounted) setState(() => _status = '安装 OptiFine 失败：$e');
    } finally {
      _activeSession = null;
      if (mounted) setState(() => _loaderBusy = false);
    }
  }

  Future<void> _openOptiFineSite() async {
    try {
      await Process.run('cmd', [
        '/c',
        'start',
        '',
        'https://optifine.net/downloads',
      ]);
    } catch (e) {
      widget.onWarn('打开官网失败：$e，请手动访问 https://optifine.net/downloads');
    }
  }

  Future<void> _installLoader(String mcVersion, ModLoaderKind kind) async {
    final mc = mcVersion.trim();
    if (mc.isEmpty) {
      widget.onWarn('先选一个 MC 版本');
      return;
    }
    final isForgeLike =
        kind == ModLoaderKind.forge || kind == ModLoaderKind.neoForge;
    final label = switch (kind) {
      ModLoaderKind.forge => 'Forge',
      ModLoaderKind.neoForge => 'NeoForge',
      ModLoaderKind.fabric => 'Fabric',
      ModLoaderKind.quilt => 'Quilt',
    };

    setState(() {
      _loaderBusy = true;
      _status = '正在解析 $label 版本…';
    });

    final tracker = DownloadManager.instance.startStaged(
      '安装 $label 加载器',
      stages: const ['加载器', '加载器库', '安装包', '安装'],
    );
    _activeSession = tracker.session;
    try {
      // 自动选版：Forge/NeoForge 联网解析推荐版；Fabric/Quilt 留空由安装函数选。
      var loaderVer = _loaderVersion.trim();
      if (loaderVer.isEmpty && isForgeLike) {
        loaderVer = await resolveLoaderVersion(kind, mc) ?? '';
      }

      String javaPath = '';
      if (isForgeLike) {
        final javas = await findJavaRuntimes(minecraftDir: _mcDir);
        if (javas.isEmpty) {
          throw Exception('未找到 Java，Forge/NeoForge 需要 Java 8+');
        }
        final java = javas.firstWhere(
          (j) => j.major >= 17,
          orElse: () => javas.first,
        );
        javaPath = java.path;
      }

      if (!mounted) {
        // 窗口已在联网解析/Java 查找期间关闭：必须终结阶段会话，
        // 否则下载管理页会留下一条永不结束的「进行中」僵尸会话。
        tracker.fail('窗口已关闭，安装中断');
        return;
      }
      setState(() => _status = '正在安装 $label（MC $mc）…');
      widget.onLog('获取加载器：$label for $mc → $_mcDir');

      void report(DownloadTaskProgress p) {
        tracker.report(p);
        if (!mounted) return;
        setState(() => _status = '${p.stage}：${p.message}');
      }

      final id = isForgeLike
          ? await installForgeLike(
              _mcDir,
              mcVersion: mc,
              loaderVersion: loaderVer,
              javaPath: javaPath,
              neoForge: kind == ModLoaderKind.neoForge,
              source: _source,
              onProgress: report,
              cancel: () => _cancelRequested || tracker.cancelled,
              gate: tracker.gate.gate,
            )
          : await installFabricLike(
              _mcDir,
              mcVersion: mc,
              quilt: kind == ModLoaderKind.quilt,
              loaderVersion: loaderVer,
              source: _source,
              onProgress: report,
              cancel: () => _cancelRequested || tracker.cancelled,
              gate: tracker.gate.gate,
            );
      tracker.finish();
      if (!mounted) return;
      widget.onLog('$label 安装完成：$id');
      _notifyInstalled(_mcDir, id);
      widget.onLoaderInstalled?.call(id);
      if (mounted) {
        setState(() => _status = '✓ 已安装 $id，已加入版本管理');
      }
    } on DownloadCancelledError {
      tracker.fail('已取消');
      if (mounted) setState(() => _status = '已取消安装 $label');
    } catch (e) {
      tracker.fail(e);
      widget.onWarn('安装 $label 失败：$e');
      if (mounted) setState(() => _status = '安装失败：$e');
    } finally {
      _activeSession = null;
      if (mounted) setState(() => _loaderBusy = false);
    }
  }
}
