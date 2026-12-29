part of 'main.dart';

extension _HomePages on _HomePageState {
  /// 所有模块常驻（IndexedStack）：切换只是显隐，不销毁 State。
  /// 这样「批量里加入的 mod 列表」「下载队列」「整合包进度」等
  /// 切到其他模块再切回来都不会被清空（修复此前切模块丢数据的 bug）。
  /// 日志页是 Stateless，每次重建都会读取最新的 _log / _issues，实时性不受影响。
  Widget _pageFor(int tab) {
    // 切页过渡：整个 IndexedStack 淡入 + 轻微右滑进场（借鉴 PCL2 原生切页）。
    // 子页仍是同一棵 IndexedStack 树（ValueKey 固定），State 常驻不被销毁。
    // opacity 下限恒为 0.88：即便窗口未激活导致 Ticker 停摆、动画卡在起点，
    // 页面也不会全透明白屏，最多少了淡入效果，内容始终可见可读。
    return FadeTransition(
      opacity: _pageCtrl.drive(
        Tween<double>(
          begin: 0.88,
          end: 1.0,
        ).chain(CurveTween(curve: Curves.easeOutCubic)),
      ),
      child: SlideTransition(
        position: _pageCtrl.drive(
          Tween<Offset>(
            begin: const Offset(0.014, 0),
            end: Offset.zero,
          ).chain(CurveTween(curve: Curves.easeOutCubic)),
        ),
        child: IndexedStack(
          index: tab,
          // 懒加载：仅挂载已访问过的页，其余等尺寸占位（PCL 式首开才建）。
          children: lazyBuildPages([
            SingleFileTab(
              key: const ValueKey('single'),
              cfg: _cfg,
              onLog: _logMsg,
              onWarn: _warnMsg,
              log: _log,
              failureQueue: _failureQueue,
              onFailuresChanged: _refreshFailureCount,
              onOpenDiagnostics: () => _goTab(21),
            ),
            BatchTab(
              key: _batchKey,
              cfg: _cfg,
              onLog: _logMsg,
              onWarn: _warnMsg,
              failureQueue: _failureQueue,
              onFailuresChanged: _refreshFailureCount,
              onOpenDiagnostics: () => _goTab(21),
              onCountChanged: (n) {
                if (mounted && _batchCount != n) {
                  _refreshUi(() => _batchCount = n);
                }
              },
            ),
            GlossaryTab(
              key: const ValueKey('glossary'),
              cfg: _cfg,
              onLog: _logMsg,
            ),
            // 索引 3/4：与数据包/资源包/光影包一致，复用下载中心面板，只换初始分类。
            _resourceCenterPanel(CenterKind.mod),
            _resourceCenterPanel(CenterKind.modpack),
            StatsTab(key: const ValueKey('stats'), cfg: _cfg),
            HardcodedTab(
              key: const ValueKey('hardcoded'),
              cfg: _cfg,
              onLog: _logMsg,
              onWarn: _warnMsg,
            ),
            SettingsTab(
              key: const ValueKey('settings'),
              initialSection: SettingsSection.appearance,
              cfg: _cfg,
              onLog: _logMsg,
              onThemeChanged: widget.onThemeChanged,
              onOpenHelp: () => _goTab(24),
              // 打包诊断包时实时取主界面最近日志（_log 最新在前）。
              // 先 flush 缓冲，否则最近 120 ms 内打的日志会漏进诊断包。
              recentLogProvider: () => _flushLogNow()
                  .split('\n')
                  .where((s) => s.trim().isNotEmpty)
                  .take(300)
                  .toList(),
            ),
            LogTab(key: const ValueKey('log'), log: _log, issues: _issues),
            LauncherTab(
              key: _launcherKey,
              cfg: _cfg,
              onLog: _logMsg,
              onWarn: _warnMsg,
              onNavigate: (tab) => _goTab(tab),
              onModpackInstall: (packPath) =>
                  _openModpackInstallDialog(packPath: packPath),
              onSearchMod: _searchModFromHealth,
              onOpenSkinEdit: () =>
                  unawaited(_openSkinCraft(SkinCraftStartMode.edit)),
              onOpenSkinCraft: () =>
                  unawaited(_openSkinCraft(SkinCraftStartMode.ai)),
              // 启动页改写过 launcher.json（迁移游戏根 / 切目录）后回读副本，
              // 否则存档、体检、资源下载仍用迁移前的目录。
              onStoreChanged: () {
                if (!mounted) return;
                _refreshUi(
                  () => _resourceStore = LauncherStore.load(_cfg.dataDir),
                );
              },
            ),
            WorkshopTab(
              cfg: _cfg,
              onLog: _logMsg,
              onWarn: _warnMsg,
              onOpenJar: () => _goTab(0),
              onOpenModpack: () => _goTab(15),
            ),
            // 索引 11-14：资源获取栏的原版游戏 / 资源包 / 光影 / 数据包入口。
            VanillaDownloadTab(
              key: const ValueKey('vanilla'),
              cfg: _cfg,
              onLog: _logMsg,
              onWarn: _warnMsg,
              onInstalled: () => _launcherKey.currentState?.refreshInstances(),
              // 装完直接登记进版本管理并选中：和整合包安装一样，回列表就能启动。
              onVersionInstalled: (dir, id) => _launcherKey.currentState
                  ?.registerInstalledVersion(dir, versionId: id),
              // 获取加载器后切到新版本，当前实例立即生效。
              onLoaderInstalled: (id) =>
                  _launcherKey.currentState?.selectVersion(id),
            ),
            _resourceCenterPanel(CenterKind.resourcepack),
            _resourceCenterPanel(CenterKind.shader),
            _resourceCenterPanel(CenterKind.datapack),
            // 索引 15：整合包汉化工作流（从「资源获取」迁到「汉化工具」）。
            ModpackTab(
              key: const ValueKey('modpack_localize'),
              cfg: _cfg,
              onLog: _logMsg,
              onWarn: _warnMsg,
              onNavigateDownload: () => _goTab(4),
              onOpenWorkshop: (dir) => _openWorkshopWithDir(dir),
              pendingPackPath: _pendingModpackPackPath,
              onInstallInLauncher: (packPath) =>
                  _openModpackInstallDialog(packPath: packPath),
            ),
            // 索引 16：存档管理（备份 / 还原 / 移除）。
            SavesTab(
              key: const ValueKey('saves'),
              // 隔离版本的存档在 versions/<id>/saves，不在游戏根：这里传
              // 「该实例实际使用的游戏目录」，否则备份页会显示「没有存档」。
              minecraftDir: _effectiveGameDirForSaves(),
              onLog: _logMsg,
              onWarn: _warnMsg,
            ),
            // 索引 17：Mod 健康诊断（缺前置 / 版本 / 加载器 / 重复）。
            ModHealthTab(
              key: const ValueKey('mod_health'),
              minecraftDir: _minecraftDir,
              instance: _launcherKey.currentState?.currentInstance,
              isolation:
                  _launcherKey.currentState?.versionIsolationForUi ??
                  kIsolationAuto,
              onLog: _logMsg,
              onWarn: _warnMsg,
              onSearchMod: _searchModFromHealth,
            ),
            // 索引 18：FTB Quests 任务文本翻译（实例 config/ftbquests/*.snbt）。
            FtbQuestsTab(
              key: const ValueKey('ftb_quests'),
              cfg: _cfg,
              onLog: _logMsg,
              onWarn: _warnMsg,
            ),
            // 索引 19：Patchouli 手册翻译（jar 内 patchouli_books 的 en_us JSON → zh_cn）。
            PatchouliTab(
              key: const ValueKey('patchouli'),
              cfg: _cfg,
              onLog: _logMsg,
              onWarn: _warnMsg,
            ),
            // 索引 20：光影包汉化（只翻译 shaders/lang/en_US.lang，不动 GLSL）。
            ShaderTab(
              key: const ValueKey('shader'),
              cfg: _cfg,
              onLog: _logMsg,
              onWarn: _warnMsg,
            ),
            // 索引 21：失败队列 / 任务进度快照 / 结构化诊断日志。
            FailureQueueTab(
              key: const ValueKey('failure_diagnostics'),
              cfg: _cfg,
              failureQueue: _failureQueue,
              onLog: _logMsg,
              onWarn: _warnMsg,
              onFailuresChanged: _refreshFailureCount,
              logText: _log,
            ),
            // 索引 22：定稿的 PCL 风格启动首页。左侧启动与实例仍调用原
            // LauncherTabState，右侧是真实 WebView2 3D 皮肤舞台。
            LaunchHomePage(
              key: _homeKey,
              cfg: _cfg,
              snapshotProvider: _homeSnapshot,
              onLaunch: () async {
                final state = _launcherKey.currentState;
                if (state == null) {
                  _warnMsg('启动器尚未初始化，请从“版本选择”重新打开游戏中心。');
                  return;
                }
                await state.launchFromHome();
              },
              onStop: () async {
                await _launcherKey.currentState?.stopFromHome();
              },
              onVersionSelect: () =>
                  unawaited(_launcherKey.currentState?.showInstanceDrawer()),
              onInstanceSettings: () {
                _launcherKey.currentState?.showInstanceWorkspace(tab: 2);
                _goTab(9);
              },
              onAccount: () {
                _launcherKey.currentState?.showAccountPage();
                _goTab(9);
              },
              onOpenSkinLibrary: _openSkinLibrary,
              onOpenSkinEdit: () =>
                  unawaited(_openSkinCraft(SkinCraftStartMode.edit)),
              onOpenSkinCraft: () =>
                  unawaited(_openSkinCraft(SkinCraftStartMode.ai)),
              onLog: _logMsg,
              onWarn: _warnMsg,
            ),
            // 索引 23：独立下载管理页，与任务中心互补（下载专用视图）。
            DownloadManagerPanel(
              key: const ValueKey('download_manager'),
              onLog: _logMsg,
              onNavigate: (tab) => _goTab(tab),
            ),
            // 索引 24：帮助中心，F1 与设置页共用同一份教程数据。
            HelpCenter(
              key: const ValueKey('help_center'),
              onNavigate: (tab) => _goTab(tab),
              recentLogProvider: _flushLogNow,
            ),
            // 索引 25：全局皮肤管理（开始栏入口）。
            SkinTab(
              key: const ValueKey('skin'),
              cfg: _cfg,
              onLog: _logMsg,
              onWarn: _warnMsg,
              onBack: () => _goTab(22),
              onOpenAccount: () {
                _launcherKey.currentState?.showAccountPage();
                _goTab(9);
              },
              onOpenEdit: () =>
                  unawaited(_openSkinCraft(SkinCraftStartMode.edit)),
              onOpenCraft: () =>
                  unawaited(_openSkinCraft(SkinCraftStartMode.ai)),
            ),
            // 索引 26：服务器插件汉化（plugin.yml / config / messages 里的文案）。
            ServerPluginTab(
              key: const ValueKey('server_plugin'),
              cfg: _cfg,
              onLog: _logMsg,
              onWarn: _warnMsg,
            ),
            // 索引 27：任务书汉化（BetterQuesting / HQM 的 JSON 任务文案）。
            BqQuestTab(
              key: const ValueKey('bq_quest'),
              cfg: _cfg,
              onLog: _logMsg,
              onWarn: _warnMsg,
            ),
            // 索引 28：脚本汉化（KubeJS .js / CraftTweaker .zs 的显示文本）。
            ScriptTab(
              key: const ValueKey('script'),
              cfg: _cfg,
              onLog: _logMsg,
              onWarn: _warnMsg,
            ),
            // 索引 29：工具 · 打包与分发（标准 mrpack / 完整包 / 分享与增量更新）。
            PackShareTab(
              key: const ValueKey('pack_share'),
              cfg: _cfg,
              onLog: _logMsg,
              onWarn: _warnMsg,
            ),
            // 索引 30：汉化 · 高级内容总览（效果图 22），点击卡片进入原工具页。
            LocalizeAdvancedHubPage(
              key: const ValueKey('localize_advanced_hub'),
              onOpenTab: _goTab,
            ),
            // 索引 31：汉化 · 翻译服务（效果图 24），复用设置页翻译分类。
            SettingsTab(
              key: const ValueKey('localize_translation'),
              initialSection: SettingsSection.translation,
              embeddedInLocalize: true,
              cfg: _cfg,
              onLog: _logMsg,
              onThemeChanged: widget.onThemeChanged,
              onOpenHelp: () => _goTab(24),
            ),
            // 索引 32：汉化 · 实例（从启动器实例列表选择，勾选 Mod/任务书/手册）。
            InstanceLocalizeTab(
              key: const ValueKey('instance_localize'),
              cfg: _cfg,
              onLog: _logMsg,
              onWarn: _warnMsg,
            ),
          ], _builtTabs),
        ),
      ),
    );
  }

  /// 整合包安装弹窗：游戏中心点「安装整合包」就地弹出，不再切到
  /// 「资源下载 → 整合包」先等那一页的搜索/热门列表加载。
  ///
  /// [packPath] 非空时预填为待安装包（汉化产物、资源下载里选中的 mrpack）。
  Future<void> _openModpackInstallDialog({String packPath = ''}) async {
    final store = LauncherStore.load(_cfg.dataDir);
    final javas = _launcherKey.currentState?.availableJavas;
    // 允许点背景 / ESC 关闭：安装本身在卡片内部管理进度（有「取消」按钮）。
    // 但安装 / 补下进行中由 onBusyChanged 通知，PopScope 会拦截关闭并禁用
    // 关闭按钮 —— 否则弹框关掉后安装仍在后台继续写目录，重开再点安装可能
    // 对同一目录并发安装。要中止请点卡片里的「取消」，结束或取消后可关闭。
    final installing = ValueNotifier<bool>(false);
    var dialogClosed = false;
    try {
      await showDialog<void>(
        context: context,
        barrierDismissible: true,
        builder: (ctx) {
          return ValueListenableBuilder<bool>(
            valueListenable: installing,
            builder: (ctx, busy, _) {
              final c = McColors.of(ctx);
              return PopScope(
                canPop: !busy,
                child: Dialog(
                  backgroundColor: c.card,
                  insetPadding: const EdgeInsets.symmetric(
                    horizontal: 32,
                    vertical: 28,
                  ),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                    side: BorderSide(color: c.line),
                  ),
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(
                      maxWidth: 860,
                      maxHeight: 780,
                    ),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Padding(
                          padding: const EdgeInsets.fromLTRB(18, 10, 8, 6),
                          child: Row(
                            children: [
                              Icon(
                                Icons.inventory_2_outlined,
                                size: 18,
                                color: c.grass,
                              ),
                              const SizedBox(width: 8),
                              const Expanded(
                                child: Text(
                                  '安装整合包',
                                  style: TextStyle(
                                    fontSize: 15,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                              IconButton(
                                tooltip: busy ? '安装进行中，请先取消或等待完成' : '关闭',
                                icon: const Icon(Icons.close, size: 18),
                                onPressed: busy
                                    ? null
                                    : () => Navigator.of(ctx).pop(),
                              ),
                            ],
                          ),
                        ),
                        Divider(height: 1, color: c.line),
                        Flexible(
                          child: SingleChildScrollView(
                            padding: const EdgeInsets.fromLTRB(16, 12, 16, 18),
                            child: ModpackInstallCard(
                              c: c,
                              store: store,
                              cfg: _cfg,
                              dataDir: _cfg.dataDir,
                              javas: javas ?? const [],
                              onLog: _logMsg,
                              onWarn: _warnMsg,
                              onInstalled: () {
                                _logInstalled();
                                // 安装完成后再刷一次实例缓存：登记走 gameLibrary、
                                // 与当前游戏根缓存是两条链路，补刷一次避免列表滞后。
                                _launcherKey.currentState?.refreshInstances();
                              },
                              onModpackInstalled: (dir, name) => _launcherKey
                                  .currentState
                                  ?.registerInstalledModpack(
                                    dir,
                                    name,
                                    _launcherKey
                                            .currentState
                                            ?.currentInstance
                                            ?.mcVersion ??
                                        '',
                                  ),
                              pendingModpackPath: packPath.isEmpty
                                  ? null
                                  : packPath,
                              onOpenModpackCenter: () {
                                Navigator.of(ctx).pop();
                                _goTab(15);
                              },
                              onBusyChanged: (v) {
                                if (!dialogClosed) installing.value = v;
                              },
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              );
            },
          );
        },
      );
    } finally {
      dialogClosed = true;
      installing.dispose();
    }
  }

  /// 资源获取栏各独立入口：统一复用下载中心面板，只是初始分类不同。
  Widget _resourceCenterPanel(CenterKind kind) {
    final s = _resourceStore;
    final mcDir = s.minecraftDir.isNotEmpty
        ? s.minecraftDir
        : '${_cfg.dataDir}${Platform.pathSeparator}.minecraft';
    final modsDir = '$mcDir${Platform.pathSeparator}mods';
    final instance = _launcherKey.currentState?.currentInstance;
    return DownloadCenterPanel(
      key: ValueKey('center_${kind.name}'),
      c: McColors.of(context),
      mcDir: mcDir,
      modsDir: modsDir,
      // 资源获取页：默认下载到 MC 汉化启动器安装路径下对应子目录。
      downloadScope: 'resource',
      // Mod 下载跟随当前实例的版本/加载器，其余分类留空不筛选。
      gameVersion: kind == CenterKind.mod ? (instance?.mcVersion ?? '') : '',
      loader: kind == CenterKind.mod ? (instance?.loader ?? '') : '',
      onLog: _logMsg,
      onWarn: _warnMsg,
      onInstalled: _logInstalled,
      // 仅 Mod 分类启用「下载并汉化」一键链路。
      onLocalizeAfterDownload: kind == CenterKind.mod
          ? _localizeAndInstall
          : null,
      // 整合包下载完成后弹窗询问：自带 mod 的包带路径到「整合包汉化」预填。
      // 不再按入口分类限制——面板内可切换分类，回调必须无条件传入才不会丢。
      onModpackDownloaded: (path) {
        _refreshUi(() => _pendingModpackPackPath = path);
        _goTab(15);
      },
      // 清单型 mrpack（不含 mods 文件夹）：确认后直接弹安装窗，就地选目录
      // 安装，不再把用户甩到另一个页面。
      onModpackInstallRequested: (path) =>
          _openModpackInstallDialog(packPath: path),
      dataDir: _cfg.dataDir,
      cfg: _cfg,
      initialKind: kind,
      // 只给 Mod 下载入口传搜索词（健康诊断「去下载」）。
      searchHint: kind == CenterKind.mod ? _downloadSearchHint : null,
    );
  }

  /// 从 Mod 健康诊断跳到 Mod 下载并预填关键词。
  void _searchModFromHealth(String query) {
    final q = query.trim();
    if (q.isEmpty) return;
    // 先清空再设值，保证同一个词重复点击也能触发 didUpdateWidget 重新搜索。
    _refreshUi(() => _downloadSearchHint = null);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _refreshUi(() => _downloadSearchHint = q);
      _goTab(3);
    });
  }

  /// 从整合包汉化跳到汉化工坊，并把解包目录设为待翻译目录。
  /// 懒加载后 workshop 可能还没挂载，先切页，下一帧再写目录。
  void _openWorkshopWithDir(String dir) {
    _goTab(1);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _batchKey.currentState?.addInputDir(dir);
    });
  }

  void _logInstalled() => _logMsg('资源已下载到游戏目录');
}
