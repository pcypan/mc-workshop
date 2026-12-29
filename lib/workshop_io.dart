part of 'workshop_tab.dart';

extension _WorkshopIo on WorkshopTabState {
  void _useLauncherDir() {
    final store = LauncherStore.load(widget.cfg.dataDir);
    if (store.minecraftDir.isEmpty) {
      widget.onWarn('启动器还没有设置 Minecraft 目录，请先在「游戏启动」里选择。');
      return;
    }
    _loadInputDir(
      store.minecraftDir,
      log: '汉化工坊已载入启动器目录：${store.minecraftDir}',
    );
  }

  Future<void> _pickOutputFile() async {
    final dir = await FilePicker.platform.getDirectoryPath(
      dialogTitle: '选择资源包导出目录',
    );
    if (dir == null || !mounted) return;
    _refreshUi(
      () => _outCtl.text = '$dir${Platform.pathSeparator}MC汉化启动器汉化包.zip',
    );
    _persist();
  }

  Future<void> _pickInstanceDir() async {
    final dir = await FilePicker.platform.getDirectoryPath(
      dialogTitle: '选择游戏实例目录（.minecraft 或版本目录）',
    );
    if (dir == null || !mounted) return;
    _refreshUi(() => _instanceCtl.text = dir);
    _persist();
  }

  void _useLauncherInstance() {
    final store = LauncherStore.load(widget.cfg.dataDir);
    if (store.minecraftDir.isEmpty) {
      widget.onWarn('启动器还没有设置 Minecraft 目录，请先手动选择实例目录。');
      return;
    }
    _refreshUi(() => _instanceCtl.text = store.minecraftDir);
    _persist();
    widget.onLog('已载入启动器游戏目录：${store.minecraftDir}');
  }

  /// 一键汉化：扫描目录 → 翻译 → 导出资源包 → 应用到实例，一条龙跑完。
  /// 这是把 one_click_flow 的现成编排接进 UI，保留下方手动分步入口供精细控制。
  Future<void> _oneClickLocalize() async {
    if (_running || _oneClickRunning) return;
    final dir = _dirCtl.text.trim();
    if (dir.isEmpty || !Directory(dir).existsSync()) {
      widget.onWarn('请先选择存在的 Mod 目录（.minecraft / mods / 整合包目录）。');
      return;
    }
    if (!_ensureApiReady()) return;
    _persist();

    final stopwatch = Stopwatch()..start();
    _refreshUi(() {
      _oneClickRunning = true;
      _oneClickStage = oneClickStageLabel(OneClickStage.scanning);
      _oneClickProgress = 0.05;
      _oneClickResult = null;
      _oneClickElapsed = '';
    });
    final cfg = widget.cfg;
    final instance = _instanceCtl.text.trim();
    final applyToInstance =
        instance.isNotEmpty && Directory(instance).existsSync();
    try {
      final result = await runOneClickLocalize(
        cfg: cfg,
        modsDir: dir,
        instanceDir: instance,
        gameVersion: _versionCtl.text.trim().isEmpty
            ? '1.20.4'
            : _versionCtl.text.trim(),
        onStage: (stage) {
          if (!mounted) return;
          _refreshUi(() {
            _oneClickStage = oneClickStageLabel(stage);
            switch (stage) {
              case OneClickStage.scanning:
                _oneClickProgress = 0.05;
              case OneClickStage.translating:
                _oneClickProgress = 0.1;
              case OneClickStage.exporting:
                _oneClickProgress = 0.92;
              case OneClickStage.applying:
                _oneClickProgress = 0.96;
              case OneClickStage.done:
                _oneClickProgress = 1;
            }
          });
        },
        onProgress: (done, total) {
          if (!mounted) return;
          _refreshUi(() {
            // 翻译阶段占 10%~90%。
            _oneClickProgress = total <= 0
                ? 0.1
                : 0.1 + (done / total).clamp(0.0, 1.0) * 0.8;
          });
        },
        applyToInstance: applyToInstance,
      );
      if (!mounted) return;
      final seconds = (stopwatch.elapsedMilliseconds / 1000).toStringAsFixed(1);
      _refreshUi(() {
        _oneClickResult = result;
        _oneClickElapsed = seconds;
        _oneClickStage = result.ok
            ? (applyToInstance ? '一键完成：已翻译并装入实例' : '一键完成：已翻译并导出资源包')
            : '一键失败：${result.error}';
      });
      if (result.ok) {
        // 一键链路可能改了配置（词库回填）与实例包，同步就地标识。
        // packPath 现在是文件夹形态（resourcepacks/mcworkshop_zh），不是 zip，
        // 上次用 File(...).uri 取名字会拿到「mcworkshop_zh」但语义对不上；
        // 统一让 core 的 helper 给出资源包 ID 去掉 file/ 的名字。
        if (applyToInstance) {
          final ownId = result.packPath == null
              ? null
              : findOwnLocalizePackId(instance);
          if (ownId != null) {
            final name = ownId.startsWith('file/') ? ownId.substring(5) : ownId;
            _refreshUi(() => _appliedPack = name);
          } else if (result.packPath != null) {
            _refreshUi(
              () =>
                  _appliedPack = result.packPath!.split(RegExp(r'[\\/]')).last,
            );
          }
        }
        _translationDirty = false;
        widget.onLog(
          '一键汉化完成：${result.modCount} 个 Mod，新译 ${result.appliedKeys} 条，'
          '校验拦截 ${result.rejectedKeys} 条，耗时 $_oneClickElapsed 秒，'
          '资源包：${result.packPath ?? '-'}',
        );
        // 合并调用后 warnings 可能上百条（保留原文 / 同名不同译跳过等），
        // 普通提示写日志防刷屏；含「失败」的可操作错误仍弹 Toast。
        for (final w in result.warnings) {
          if (w.contains('失败')) {
            widget.onWarn(w);
          } else {
            widget.onLog('⚠ $w');
          }
        }
      } else {
        widget.onWarn('一键汉化失败：${result.error}');
      }
    } catch (e) {
      if (!mounted) return;
      _refreshUi(() => _oneClickStage = '一键失败：$e');
      widget.onWarn('一键汉化失败：$e');
    } finally {
      if (mounted) _refreshUi(() => _oneClickRunning = false);
    }
  }

  Future<void> _applyToInstance() async {
    if (_running) return;
    final zip = _outCtl.text.trim();
    if (zip.isEmpty || !File(zip).existsSync()) {
      widget.onWarn('资源包还没导出，请先点「导出资源包」。');
      return;
    }
    final instance = _instanceCtl.text.trim();
    if (instance.isEmpty || !Directory(instance).existsSync()) {
      widget.onWarn('请先选择存在的游戏实例目录（.minecraft 或版本目录）。');
      return;
    }
    if (_translationDirty) {
      widget.onWarn(
        '检测到翻译后尚未重新导出：现在应用的是上一次导出的旧包。'
        '请先点「导出资源包」覆盖生成新包，再应用到实例。',
      );
      return;
    }
    _refreshUi(() {
      _running = true;
      _phase = '正在应用到游戏实例…';
    });
    try {
      final result = await applyWorkshopPackInIsolate(
        sourceZip: zip,
        instanceDir: instance,
      );
      if (!mounted) return;
      final name = File(zip).uri.pathSegments.last;
      _refreshUi(() {
        _appliedPack = name;
        _phase = '';
      });
      widget.onLog(
        '已应用到实例：$instance —— ${result.packId}'
        '${result.copied ? '（已复制 zip）' : '（文件已是最新）'}，'
        '${result.optionsUpdated ? '已自动启用' : '启用列表无需改动'}。'
        '启动游戏即可验证。',
      );
      for (final warning in result.warnings) {
        widget.onWarn(warning);
      }
    } catch (e) {
      if (!mounted) return;
      _refreshUi(() => _phase = '');
      widget.onWarn('应用到实例失败：$e');
    } finally {
      if (mounted) _refreshUi(() => _running = false);
    }
  }

  Future<void> _removeFromInstance() async {
    if (_running) return;
    final instance = _instanceCtl.text.trim();
    final name = _appliedPack;
    if (instance.isEmpty || !Directory(instance).existsSync() || name == null) {
      widget.onWarn('当前实例没有已应用的汉化包。');
      return;
    }
    final messenger = ScaffoldMessenger.of(context); // await 前捕获
    _refreshUi(() {
      _running = true;
      _phase = '正在移除汉化包…';
    });
    try {
      final result = removeWorkshopPack(
        instanceDir: instance,
        packFileName: name,
      );
      if (!mounted) return;
      _refreshUi(() {
        _appliedPack = null;
        _phase = '';
      });
      final isFolder = !name.toLowerCase().endsWith('.zip');
      widget.onLog(
        '已从实例移除汉化包：$instance —— ${result.packId}'
        '${result.backupPath == null ? '' : '（${isFolder ? '文件夹' : 'zip'} 已移到隐藏备份目录，未删除）'}。',
      );
      for (final warning in result.warnings) {
        widget.onWarn(warning);
      }
      // 移除是可逆的（zip 移到隐藏备份），直接执行 + 撤销条。
      messenger.showSnackBar(
        SnackBar(
          content: const Text('已移除实例汉化包'),
          duration: const Duration(seconds: 6),
          action: SnackBarAction(
            label: '撤销',
            onPressed: () {
              final undo = undoRemoveWorkshopPack(
                instanceDir: instance,
                packFileName: name,
                movedTo: result.backupPath,
              );
              if (mounted) _refreshUi(() => _appliedPack = name);
              for (final w in undo.warnings) {
                widget.onWarn(w);
              }
              widget.onLog('已撤销移除，汉化包重新启用：${undo.packId}');
            },
          ),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      _refreshUi(() => _phase = '');
      widget.onWarn('移除汉化包失败：$e');
    } finally {
      if (mounted) _refreshUi(() => _running = false);
    }
  }
}
