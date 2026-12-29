part of 'main.dart';

extension _HomeStartup on _HomePageState {
  /// 启动时整理旧布局：`<安装目录>\versions` → `<安装目录>\.minecraft\versions`。
  ///
  /// 只动「安装目录下那个老 versions」：同卷 rename、同名不覆盖、失败保留原文件。
  /// 迁移后重新加载 store 副本，避免各页仍拿旧目录。
  void _migrateLegacyVersionsOnStartup() {
    try {
      final r = migrateLegacyVersionsOnStartup(dataDir: _cfg.dataDir);
      if (r.moved == 0 && r.skipped == 0 && r.failed == 0) return;
      _resourceStore = LauncherStore.load(_cfg.dataDir);
      final parts = <String>[
        if (r.moved > 0) '已迁入 ${r.moved} 个版本',
        if (r.skipped > 0) '${r.skipped} 个同名版本保留在原处',
        if (r.failed > 0) '${r.failed} 个移动失败（${r.error}）',
      ];
      _logMsg(
        '旧版目录整理：${parts.join('，')}'
        ' → ${AppConfig.defaultMinecraftRoot()}',
      );
    } catch (e) {
      // 迁移失败不能让启动挂掉：版本仍在原处，只是目录没统一。
      _warnMsg('旧版目录整理失败：$e');
    }
  }

  /// 存档页要看的目录：隔离生效时是版本目录（存档/资源都落在这里），
  /// 否则是游戏根。取不到实例就退回游戏根。
  String _effectiveGameDirForSaves() {
    final st = _launcherKey.currentState;
    final inst = st?.currentInstance;
    if (st == null || inst == null) return _minecraftDir;
    return gameDirectoryFor(_minecraftDir, inst, st.versionIsolationForUi);
  }
  /// 启动后延迟检查更新：不阻塞首屏，网络失败静默（只记运行日志）。
  ///
  /// 与首次启动引导错开 3 秒，避免两个弹窗叠在一起。
  void _scheduleStartupUpdateCheck() {
    if (!_cfg.autoCheckUpdate) return;
    _updateCheckTimer?.cancel();
    _updateCheckTimer = Timer(const Duration(seconds: 3), _checkStartupUpdate);
  }

  Future<void> _checkStartupUpdate() async {
    if (!mounted) return;
    try {
      final info = await checkForUpdateWithFallback(
        _cfg.updateUrl,
        kAppVersionShort,
      );
      if (!mounted) return;
      final decision = decideStartupUpdatePrompt(
        autoCheckEnabled: _cfg.autoCheckUpdate,
        currentVersion: kAppVersionShort,
        ignoredVersion: _cfg.ignoredUpdateVersion,
        info: info,
      );
      if (!decision.shouldPrompt || info == null) {
        _logMsg('启动更新检查：${decision.reason}');
        return;
      }
      // 首次启动引导还没关时不要叠弹窗；下次启动还会再检查。
      if (Navigator.of(context).canPop()) {
        _logMsg('启动更新检查：跳过（已有引导弹窗未关闭）');
        return;
      }
      await showUpdateDialog(
        context: context,
        info: info,
        currentVersion: kAppVersionShort,
        dataDir: _cfg.dataDir,
        onLog: _logMsg,
        onIgnoreVersion: (version) async {
          _cfg
            ..ignoredUpdateVersion = version
            ..saveConfig();
          _logMsg('已忽略更新提醒：v$version');
        },
      );
    } catch (e) {
      // 启动期网络失败很常见（离线、公司防火墙、CDN 抖动），静默处理，
      // 只在运行日志留痕，不弹窗打扰。用户仍可在设置页手动检查。
      _logMsg('启动更新检查跳过：${e.toString()}');
    }
  }

  Future<void> _maybeShowWelcome() async {
    if (!mounted || _cfg.hasSeenWelcome) return;
    final action = await showWelcomeIfNeeded(context, _cfg);
    if (!mounted) return;
    switch (action) {
      case WelcomeAction.gameCenter:
        _goTab(9);
      case WelcomeAction.download:
        _goTab(3);
      case WelcomeAction.workshop:
        _goTab(1);
      case WelcomeAction.settings:
        _goTab(7);
      case WelcomeAction.none:
        break;
    }
  }
}
