// ignore_for_file: invalid_use_of_protected_member
// part of 同一 library：实例工作台（效果图 02-09）。
// 顶部标题「实例名 · 模组/联机/诊断/实例设置」+ 页签 + 当前实例胶囊，
// 所有数据与启动逻辑仍复用 LauncherTabState。
part of 'launcher_tab.dart';

extension _LauncherWorkspace on LauncherTabState {
  static const List<String> _workspaceTabLabels = ['模组', '诊断', '实例设置'];
  static const List<String> _workspaceTabDescs = [
    '管理当前实例的模组、更新和启停状态。',
    '启动前检查缺失前置、版本不符、加载器不符和重复安装。',
    'Java、内存、窗口、隔离、启动前命令和版本组件都只针对当前实例。',
  ];

  void _showInstanceWorkspaceImpl({int tab = 0}) {
    if (!mounted) return;
    setState(() {
      _instanceWorkspace = true;
      _standaloneMultiplayer = false;
      _workspaceTab = tab.clamp(0, 2);
      _builtWorkspaceTabs.add(_workspaceTab);
    });
    if (_workspaceTab == 0) _loadMods();
    if (_workspaceTab == 1 && _workspaceDiagTab == 0) {
      _ensureWorkspaceHealthScan();
    }
  }

  void _selectWorkspaceTab(int tab) {
    setState(() {
      _workspaceTab = tab;
      _builtWorkspaceTabs.add(tab);
    });
    if (tab == 0) _loadMods();
    if (tab == 1 && _workspaceDiagTab == 0) {
      _ensureWorkspaceHealthScan();
    }
  }

  Widget _modsPanel(McColors c) {
    return ModsPanel(
      c: c,
      mods: _mods,
      loading: _loadingMods,
      modsDir: _modsDir,
      onToggle: _toggleMod,
      onTrash: _trashMod,
      onBatchToggle: _batchSetModsEnabled,
      onBatchTrash: _batchTrashMods,
      onRefresh: _loadMods,
      onOpenDir: () => LauncherTabState._openPath(_modsDir),
      onOpenTrash: _openModTrash,
      onInstallFiles: _installModFiles,
      updateInfos: _modUpdateInfos,
      checkingUpdates: _checkingModUpdates,
      onCheckUpdates: _checkModUpdates,
      onUpdateMod: _updateMod,
      onBatchUpdate: _batchUpdateMods,
    );
  }

  Widget _logPanel(McColors c) {
    return Column(
      children: [
        _multiSessionBar(c),
        Expanded(
          child: LaunchLogPanel(
            c: c,
            phase: _phase,
            lines: _logLines,
            running: _running,
            onStop: _stopGame,
            onOpenLog: () =>
                LauncherTabState._openPath('${_store.minecraftDir}${Platform.pathSeparator}logs'),
            onClear: () => setState(() => _logLines = []),
          ),
        ),
      ],
    );
  }

  Widget _crashPanel(McColors c) {
    return CrashPanel(
      c: c,
      diag: _diag,
      onOpenReport: () => LauncherTabState._openPath(_lastCrashReport ?? ''),
      onRerun: quickLaunch,
      onCopyDiagnostic: _copyDiagnostic,
      onOpenUrl: LauncherTabState._openUrl,
      onSearchMod: widget.onSearchMod,
      onAction: _handleCrashAction,
      onImportLog: _importCrashLog,
    );
  }

  Widget _buildInstanceWorkspace(BuildContext context) {
    final c = McColors.of(context);
    final inst = _instance;
    final picked = selectedInstanceTitle;
    final name = picked.isNotEmpty ? picked : '未选择实例';
    final tab = _workspaceTab;
    final suffix = tab == 1
        ? switch (_workspaceDiagTab) {
            1 => '游戏日志',
            2 => '崩溃分析',
            _ => '诊断',
          }
        : _workspaceTabLabels[tab];
    final desc = tab == 1
        ? switch (_workspaceDiagTab) {
            1 => '查看最近一次启动输出；异常退出时自动进入崩溃分析。',
            2 => '查看崩溃原因、相关 Mod 与可执行修复。',
            _ => _workspaceTabDescs[tab],
          }
        : _workspaceTabDescs[tab];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(24, 18, 24, 0),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '$name · $suffix',
                      style: TextStyle(
                        fontSize: 22,
                        fontWeight: FontWeight.w800,
                        color: c.text,
                        letterSpacing: 0.1,
                      ),
                    ),
                    const SizedBox(height: 5),
                    Text(
                      desc,
                      style: TextStyle(fontSize: 12, color: c.muted),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 14),
              _currentInstanceChip(c, inst),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(24, 14, 24, 0),
          child: Container(
            decoration: BoxDecoration(
              border: Border(bottom: BorderSide(color: c.line2)),
            ),
            child: Row(
              children: [
                for (var i = 0; i < _workspaceTabLabels.length; i++) ...[
                  InkWell(
                    key: Key('workspace_tab_$i'),
                    onTap: () => _selectWorkspaceTab(i),
                    child: Container(
                      padding: const EdgeInsets.fromLTRB(2, 0, 14, 10),
                      decoration: BoxDecoration(
                        border: Border(
                          bottom: BorderSide(
                            color: tab == i ? c.grass : Colors.transparent,
                            width: 2,
                          ),
                        ),
                      ),
                      child: Padding(
                        padding: const EdgeInsets.only(left: 12),
                        child: Text(
                          _workspaceTabLabels[i],
                          style: TextStyle(
                            fontSize: 13,
                            color: tab == i ? c.grassDeep : c.text2,
                            fontWeight: tab == i ? FontWeight.w700 : FontWeight.w500,
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
                const Spacer(),
                if (_phase != GamePhase.idle)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: McPill(_phase.label, tone: McTone.run),
                  ),
              ],
            ),
          ),
        ),
        Expanded(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(24, 12, 24, 16),
            child: _workspaceBody(c, inst),
          ),
        ),
      ],
    );
  }

  Widget _currentInstanceChip(McColors c, InstanceInfo? inst) {
    final label = inst == null ? '选择实例' : selectedInstanceTitle;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        key: const Key('workspace_instance_chip'),
        borderRadius: BorderRadius.circular(10),
        onTap: showInstanceDrawer,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 10),
          decoration: BoxDecoration(
            color: c.card,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: c.line),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.widgets_outlined, size: 15, color: c.text2),
              const SizedBox(width: 7),
              Text('当前实例', style: TextStyle(fontSize: 11.5, color: c.muted)),
              const SizedBox(width: 8),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 240),
                child: Text(
                  label,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w700,
                    color: c.text,
                  ),
                ),
              ),
              const SizedBox(width: 4),
              Icon(Icons.chevron_right_rounded, size: 17, color: c.muted),
            ],
          ),
        ),
      ),
    );
  }

  Widget _workspaceBody(McColors c, InstanceInfo? inst) {
    if (_workspaceTab != 2 && inst == null) return _workspaceEmpty(c);
    return IndexedStack(
      index: _workspaceTab,
      children: lazyBuildPages([
        _modsPanel(c),
        _workspaceDiagnostics(c),
        _workspaceSettings(c, inst),
      ], _builtWorkspaceTabs),
    );
  }

  /// 效果图 04：左侧分类导航 + 右侧指标卡与设置内容。
  Widget _workspaceSettings(McColors c, InstanceInfo? inst) {
    if (inst == null) return _settingsPanel(c);
    const labels = ['Java 与内存', '性能与窗口', '版本隔离与启动命令', '实例覆盖', '版本组件'];
    const icons = [
      Icons.memory_outlined,
      Icons.desktop_windows_outlined,
      Icons.folder_outlined,
      Icons.layers_outlined,
      Icons.widgets_outlined,
    ];
    final tab = _workspaceSettingsTab;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          width: 186,
          padding: const EdgeInsets.all(8),
          decoration: BoxDecoration(
            color: c.card,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: c.line2),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (var i = 0; i < labels.length; i++) ...[
                InkWell(
                  key: Key('workspace_settings_nav_$i'),
                  borderRadius: BorderRadius.circular(7),
                  onTap: () => setState(() => _workspaceSettingsTab = i),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 9,
                    ),
                    decoration: BoxDecoration(
                      color: tab == i ? c.grassSoft : Colors.transparent,
                      borderRadius: BorderRadius.circular(7),
                    ),
                    child: Row(
                      children: [
                        Icon(
                          icons[i],
                          size: 15,
                          color: tab == i ? c.grassDeep : c.text2,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            labels[i],
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 12,
                              color: tab == i ? c.grassDeep : c.text2,
                              fontWeight: tab == i
                                  ? FontWeight.w700
                                  : FontWeight.w500,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 2),
              ],
            ],
          ),
        ),
        const SizedBox(width: 14),
        Expanded(
          child: Container(
            decoration: BoxDecoration(
              color: c.card,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: c.line2),
            ),
            clipBehavior: Clip.antiAlias,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (tab == 0) _settingsMetrics(c, inst),
                Expanded(
                  child: LaunchSettingsPanel(
                    c: c,
                    store: _store,
                    javas: _javas,
                    instance: inst,
                    requiredJava: _requiredJava,
                    probingJava: _probingJava,
                    onChanged: () => setState(() {}),
                    onIsolationChanged: _loadMods,
                    onOpenSkinManager: () => widget.onNavigate?.call(25),
                    onProbeJava: _probeJava,
                    onJavaPicked: _handleJavaPicked,
                    onRepairComponents: _repairInstanceComponents,
                    onDownloadJava: _downloadJavaFlow,
                    onlySection: tab,
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _settingsMetrics(McColors c, InstanceInfo inst) {
    final need = inst.javaMajor > 0 ? inst.javaMajor : _requiredJava;
    final picked = _javas.where((j) => j.path == _store.javaPath).toList();
    final auto = _javas.isEmpty ? null : pickJava(_javas, _requiredJava);
    final effective = _store.javaPath.isNotEmpty
        ? (picked.isEmpty ? null : picked.first)
        : auto;
    final ok = effective != null && effective.major >= _requiredJava;
    final rec = recommendMemoryMb(modCount: inst.modsEnabled);
    Widget card(String title, String value, String sub, {Color? valueColor}) {
      return Expanded(
        child: Container(
          padding: const EdgeInsets.fromLTRB(14, 11, 14, 11),
          decoration: BoxDecoration(
            color: c.card2.withValues(alpha: 0.55),
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: c.line2),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(title, style: TextStyle(fontSize: 11, color: c.muted)),
              const SizedBox(height: 4),
              Text(
                value,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w800,
                  color: valueColor ?? c.text,
                ),
              ),
              const SizedBox(height: 3),
              Text(
                sub,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 10.5, color: c.muted),
              ),
            ],
          ),
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 4),
      child: Row(
        children: [
          card('需要 Java', '$need', '当前实例要求'),
          const SizedBox(width: 10),
          card(
            '当前运行时',
            effective == null ? '未找到' : effective.label,
            effective == null ? '点击下方重新探测' : (ok ? '已就绪' : '版本不满足'),
            valueColor: ok ? const Color(0xFF2E9B63) : c.red,
          ),
          const SizedBox(width: 10),
          card('最大内存', '${_store.maxMemoryMb} MB', '推荐：$rec MB'),
          const SizedBox(width: 10),
          card(
            '可执行文件',
            effective == null ? '—' : 'java.exe',
            effective == null ? '未探测到 Java' : 'JDK ${effective.major}',
          ),
        ],
      ),
    );
  }

  Widget _workspaceEmpty(McColors c) {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.inventory_2_outlined, size: 40, color: c.muted),
          const SizedBox(height: 10),
          Text(
            '还没有选择游戏实例',
            style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: c.text),
          ),
          const SizedBox(height: 6),
          Text(
            '点击右上角「当前实例」或从首页「版本选择」挑一个实例。',
            style: TextStyle(fontSize: 12, color: c.muted),
          ),
          const SizedBox(height: 14),
          FilledButton.icon(
            onPressed: showInstanceDrawer,
            icon: const Icon(Icons.list_alt_rounded, size: 17),
            label: const Text('版本与实例'),
          ),
        ],
      ),
    );
  }

  /// 效果图 08 / 09：诊断三页签（Mod 体检 / 游戏日志 / 崩溃分析）入口，
  /// 具体卡片与动作在 launcher_tab_diagnostics.dart 中实现。
  Widget _workspaceDiagnostics(McColors c) => _workspaceDiagnosticsPage(c);

  /// 效果图 02：右侧滑出的「版本与实例」抽屉。
  /// 搜索 + 五类筛选 + 列表；点选即切换实例，底部保留扫描 / 导入 / 刷新 / 实例设置。
  Future<void> _showInstanceDrawerImpl() async {
    if (!mounted) return;
    final searchCtl = TextEditingController();
    var filter = 0; // 0 全部 1 收藏 2 加载器 3 原版 4 隐藏
    const filters = ['全部', '收藏', '加载器', '原版', '隐藏'];
    try {
      await showGeneralDialog<void>(
        context: context,
        barrierDismissible: true,
        barrierLabel: '关闭版本与实例',
        barrierColor: Colors.black.withValues(alpha: 0.16),
        transitionDuration: const Duration(milliseconds: 180),
        pageBuilder: (dialogCtx, _, _) {
          return StatefulBuilder(
            builder: (dialogCtx, setDlg) {
              final c = McColors.of(dialogCtx);
              final query = searchCtl.text.trim().toLowerCase();
              Iterable<GameScanEntry> source = _store.gameLibrary.where((e) {
                final okFilter = switch (filter) {
                  0 => !e.hidden,
                  1 => e.isStar,
                  2 => !e.hidden &&
                      e.loader.trim().isNotEmpty &&
                      e.loader.trim().toLowerCase() != 'vanilla' &&
                      e.loader.trim() != '原版',
                  3 => !e.hidden &&
                      (e.loader.trim().isEmpty ||
                          e.loader.trim().toLowerCase() == 'vanilla' ||
                          e.loader.trim() == '原版'),
                  4 => e.hidden,
                  _ => true,
                };
                if (!okFilter) return false;
                if (query.isEmpty) return true;
                return versionFolderName(e).toLowerCase().contains(query) ||
                    e.root.toLowerCase().contains(query) ||
                    e.id.toLowerCase().contains(query) ||
                    e.mcVersion.toLowerCase().contains(query) ||
                    e.loader.toLowerCase().contains(query);
              });
              final entries = collapsePackInstances(sortGameLibrary(source));
              return Align(
                alignment: Alignment.centerRight,
                child: Material(
                  color: c.card,
                  child: Container(
                    width: 520,
                    height: double.infinity,
                    decoration: BoxDecoration(
                      color: c.card,
                      border: Border(left: BorderSide(color: c.line2)),
                      boxShadow: const [
                        BoxShadow(
                          color: Color(0x22000000),
                          blurRadius: 24,
                          offset: Offset(-6, 0),
                        ),
                      ],
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Padding(
                          padding: const EdgeInsets.fromLTRB(22, 20, 14, 10),
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      '版本与实例',
                                      style: TextStyle(
                                        fontSize: 19,
                                        fontWeight: FontWeight.w800,
                                        color: c.text,
                                      ),
                                    ),
                                    const SizedBox(height: 4),
                                    Text(
                                      '选择要启动的实例，或整理本机扫描到的版本',
                                      style: TextStyle(fontSize: 11.5, color: c.muted),
                                    ),
                                  ],
                                ),
                              ),
                              IconButton(
                                key: const Key('version_drawer_close'),
                                tooltip: '关闭',
                                onPressed: () => Navigator.of(dialogCtx).pop(),
                                icon: Icon(Icons.close_rounded, size: 20, color: c.text2),
                              ),
                            ],
                          ),
                        ),
                        Padding(
                          padding: const EdgeInsets.fromLTRB(22, 2, 22, 8),
                          child: Row(
                            children: [
                              Expanded(
                                child: SizedBox(
                                  height: 38,
                                  child: TextField(
                                    key: const Key('version_drawer_search'),
                                    controller: searchCtl,
                                    onChanged: (_) => setDlg(() {}),
                                    style: const TextStyle(fontSize: 12.5),
                                    decoration: InputDecoration(
                                      hintText: '搜索版本、整合包或目录',
                                      hintStyle: TextStyle(fontSize: 12, color: c.muted),
                                      prefixIcon: Icon(Icons.search_rounded, size: 18, color: c.muted),
                                      isDense: true,
                                      filled: true,
                                      fillColor: c.card,
                                      contentPadding: const EdgeInsets.symmetric(vertical: 8),
                                      border: OutlineInputBorder(
                                        borderRadius: BorderRadius.circular(9),
                                        borderSide: BorderSide(color: c.line2),
                                      ),
                                      enabledBorder: OutlineInputBorder(
                                        borderRadius: BorderRadius.circular(9),
                                        borderSide: BorderSide(color: c.line2),
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                              const SizedBox(width: 8),
                              Container(
                                height: 38,
                                padding: const EdgeInsets.symmetric(horizontal: 4),
                                decoration: BoxDecoration(
                                  color: c.card2,
                                  borderRadius: BorderRadius.circular(9),
                                  border: Border.all(color: c.line2),
                                ),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    for (var i = 0; i < filters.length; i++)
                                      InkWell(
                                        key: Key('version_drawer_filter_$i'),
                                        borderRadius: BorderRadius.circular(7),
                                        onTap: () => setDlg(() => filter = i),
                                        child: Container(
                                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                                          decoration: BoxDecoration(
                                            color: filter == i ? c.card : Colors.transparent,
                                            borderRadius: BorderRadius.circular(7),
                                            border: filter == i
                                                ? Border.all(color: c.line2)
                                                : null,
                                          ),
                                          child: Text(
                                            filters[i],
                                            style: TextStyle(
                                              fontSize: 11.5,
                                              color: filter == i ? c.grassDeep : c.text2,
                                              fontWeight: filter == i ? FontWeight.w700 : FontWeight.w500,
                                            ),
                                          ),
                                        ),
                                      ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ),
                        Expanded(
                          child: entries.isEmpty
                              ? Center(
                                  child: Text(
                                    '没有匹配的版本，先扫描文件夹或导入 PCL。',
                                    style: TextStyle(fontSize: 12, color: c.muted),
                                  ),
                                )
                              : ListView.separated(
                                  padding: const EdgeInsets.fromLTRB(14, 4, 14, 12),
                                  itemCount: entries.length,
                                  separatorBuilder: (_, _) => Divider(height: 1, color: c.line2),
                                  itemBuilder: (_, i) =>
                                      _versionDrawerRow(dialogCtx, c, entries[i], setDlg),
                                ),
                        ),
                        Container(
                          padding: const EdgeInsets.fromLTRB(14, 10, 14, 12),
                          decoration: BoxDecoration(
                            border: Border(top: BorderSide(color: c.line2)),
                          ),
                          child: Row(
                            children: [
                              // 四个操作按钮放进可换行容器：字号调大（全局支持
                              // 0.85~1.3 倍）时自动折到第二行，不会横向溢出；
                              // 「实例设置」固定留在右侧。
                              Expanded(
                                child: Wrap(
                                  spacing: 6,
                                  runSpacing: 6,
                                  crossAxisAlignment: WrapCrossAlignment.center,
                                  children: [
                                    _drawerFooterBtn(
                                      c,
                                      icon: Icons.folder_open_outlined,
                                      label: '扫描文件夹',
                                      onTap: () async {
                                        await _scanGamesFromFolder();
                                        setDlg(() {});
                                      },
                                    ),
                                    _drawerFooterBtn(
                                      c,
                                      icon: Icons.input_rounded,
                                      label: '导入 PCL',
                                      onTap: () async {
                                        await _importFromPcl();
                                        setDlg(() {});
                                      },
                                    ),
                                    _drawerFooterBtn(
                                      c,
                                      icon: Icons.refresh_rounded,
                                      label: '刷新',
                                      onTap: () async {
                                        await _refreshAll();
                                        setDlg(() {});
                                      },
                                    ),
                                    _drawerFooterBtn(
                                      c,
                                      key: const Key(
                                        'version_drawer_install_modpack',
                                      ),
                                      icon: Icons.inventory_2_outlined,
                                      label: '安装整合包',
                                      onTap: widget.onModpackInstall == null
                                          ? null
                                          : () {
                                              Navigator.of(dialogCtx).pop();
                                              unawaited(
                                                Future<void>.microtask(
                                                  () => widget
                                                      .onModpackInstall
                                                      ?.call(''),
                                                ),
                                              );
                                            },
                                    ),
                                  ],
                                ),
                              ),
                              TextButton(
                                key: const Key('version_drawer_settings'),
                                onPressed: () {
                                  Navigator.of(dialogCtx).pop();
                                  showInstanceWorkspace(tab: 2);
                                  widget.onNavigate?.call(9);
                                },
                                child: Text('实例设置', style: TextStyle(fontSize: 12, color: c.text2)),
                              ),
                            ],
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
        transitionBuilder: (_, animation, _, child) {
          final slide = Tween<Offset>(
            begin: const Offset(0.08, 0),
            end: Offset.zero,
          ).animate(
            CurvedAnimation(parent: animation, curve: Curves.easeOutCubic),
          );
          return FadeTransition(
            opacity: animation,
            child: SlideTransition(position: slide, child: child),
          );
        },
      );
    } finally {
      searchCtl.dispose();
    }
  }

  Widget _versionDrawerRow(
    BuildContext dialogCtx,
    McColors c,
    GameScanEntry e,
    StateSetter setDlg,
  ) {
    const tileColors = [
      Color(0xFF4A9A6B),
      Color(0xFF4E86C6),
      Color(0xFFC48A36),
      Color(0xFF58A07C),
      Color(0xFF7A879C),
      Color(0xFF9A7BC4),
    ];
    final title = versionFolderName(e);
    final isVanilla = e.loader.trim().isEmpty ||
        e.loader.trim().toLowerCase() == 'vanilla' ||
        e.loader.trim() == '原版';
    final letter = isVanilla
        ? '原'
        : (title.trim().isEmpty ? '?' : title.trim().substring(0, 1).toUpperCase());
    final selected = _isEntrySelected(e);
    final color = tileColors[e.id.hashCode.abs() % tileColors.length];
    final health = _entryHealth[e.key] ?? probeEntryHealth(e);
    final dead = health != EntryHealth.alive;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        key: Key('version_drawer_row_${e.id}'),
        borderRadius: BorderRadius.circular(10),
        onTap: () async {
          Navigator.of(dialogCtx).pop();
          await _selectGame(e);
        },
        onSecondaryTapDown: (d) => _showVersionMenu(
          e,
          d.globalPosition,
          menuContext: dialogCtx,
          onDone: () {
            if (!mounted) return;
            setDlg(() {});
            setState(() {});
          },
        ),
        child: Container(
          padding: const EdgeInsets.fromLTRB(12, 12, 10, 12),
          decoration: BoxDecoration(
            color: selected ? c.grassSoft.withValues(alpha: 0.65) : Colors.transparent,
            borderRadius: BorderRadius.circular(10),
          ),
          child: Row(
            children: [
              Container(
                width: 44,
                height: 44,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: color,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Text(
                  letter,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 16,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w700,
                              color: c.text,
                            ),
                          ),
                        ),
                        if (selected) ...[
                          const SizedBox(width: 7),
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                            decoration: BoxDecoration(
                              color: c.grassSoft,
                              borderRadius: BorderRadius.circular(5),
                            ),
                            child: Text(
                              '当前',
                              style: TextStyle(fontSize: 10, color: c.grassDeep, fontWeight: FontWeight.w700),
                            ),
                          ),
                        ],
                      ],
                    ),
                    const SizedBox(height: 3),
                    Text(
                      e.root,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 10.5, color: c.muted),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      '${e.mcVersion} · ${zhLoader(e.loader)} · ${e.modsCount} Mod',
                      style: TextStyle(fontSize: 10.5, color: c.text2),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Text(
                    dead ? '需补全' : (e.launchable ? '可启动' : '待补全'),
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                      color: dead ? c.red : const Color(0xFF2E9B63),
                    ),
                  ),
                  const SizedBox(height: 4),
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      InkWell(
                        borderRadius: BorderRadius.circular(4),
                        onTap: () {
                          _toggleGameStar(e);
                          setDlg(() {});
                          if (mounted) setState(() {});
                        },
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 2),
                          child: Text(
                            e.isStar ? '已收藏' : '收藏',
                            style: TextStyle(fontSize: 10.5, color: c.muted),
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _drawerFooterBtn(
    McColors c, {
    Key? key,
    required IconData icon,
    required String label,
    required VoidCallback? onTap,
  }) {
    return TextButton.icon(
      key: key,
      onPressed: onTap,
      icon: Icon(
        icon,
        size: 15,
        color: onTap == null ? c.muted : c.grassDeep,
      ),
      label: Text(
        label,
        style: TextStyle(
          fontSize: 12,
          color: onTap == null ? c.muted : c.text2,
        ),
      ),
      style: TextButton.styleFrom(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        backgroundColor: c.grassSoft.withValues(alpha: 0.55),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // 账户与角色（效果图 10）：左侧身份预览卡 + 右侧登录方式与外观设置。
  // 登录、离线 / 正版切换、皮肤入口都复用既有 AccountSection，不改启动链路。
  // ---------------------------------------------------------------------------

  static const List<List<Color>> _facePalette = [
    [Color(0xFF8B6B4A), Color(0xFF8B6B4A), Color(0xFF8B6B4A), Color(0xFF8B6B4A), Color(0xFF8B6B4A), Color(0xFF8B6B4A), Color(0xFF8B6B4A), Color(0xFF8B6B4A)],
    [Color(0xFF8B6B4A), Color(0xFF8B6B4A), Color(0xFF8B6B4A), Color(0xFF8B6B4A), Color(0xFF8B6B4A), Color(0xFF8B6B4A), Color(0xFF8B6B4A), Color(0xFF8B6B4A)],
    [Color(0xFF8B6B4A), Color(0xFFC69C6D), Color(0xFFC69C6D), Color(0xFFC69C6D), Color(0xFFC69C6D), Color(0xFFC69C6D), Color(0xFFC69C6D), Color(0xFF8B6B4A)],
    [Color(0xFFC69C6D), Color(0xFFC69C6D), Color(0xFFC69C6D), Color(0xFFC69C6D), Color(0xFFC69C6D), Color(0xFFC69C6D), Color(0xFFC69C6D), Color(0xFFC69C6D)],
    [Color(0xFFC69C6D), Color(0xFFC69C6D), Color(0xFFF7F2E8), Color(0xFFC69C6D), Color(0xFFC69C6D), Color(0xFFF7F2E8), Color(0xFFC69C6D), Color(0xFFC69C6D)],
    [Color(0xFFC69C6D), Color(0xFFC69C6D), Color(0xFF4A3A8C), Color(0xFFC69C6D), Color(0xFFC69C6D), Color(0xFF4A3A8C), Color(0xFFC69C6D), Color(0xFFC69C6D)],
    [Color(0xFFC69C6D), Color(0xFFC69C6D), Color(0xFFC69C6D), Color(0xFFC69C6D), Color(0xFFC69C6D), Color(0xFFC69C6D), Color(0xFFC69C6D), Color(0xFFC69C6D)],
    [Color(0xFFC69C6D), Color(0xFFC69C6D), Color(0xFF6E4B36), Color(0xFF6E4B36), Color(0xFF6E4B36), Color(0xFF6E4B36), Color(0xFFC69C6D), Color(0xFFC69C6D)],
  ];

  Widget _accountAvatar() {
    return Container(
      width: 92,
      height: 92,
      padding: const EdgeInsets.all(8),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: const Color(0xFFD6E4F5)),
        boxShadow: const [
          BoxShadow(
            color: Color(0x14000000),
            blurRadius: 12,
            offset: Offset(0, 4),
          ),
        ],
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(12),
        child: Column(
          children: [
            for (final row in _facePalette)
              Expanded(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (final col in row)
                      Expanded(child: ColoredBox(color: col)),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _accountInfoLine(McColors c, String label, String value, {Color? valueColor}) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 9),
      child: Row(
        children: [
          Text(label, style: TextStyle(fontSize: 12, color: c.muted)),
          const Spacer(),
          Flexible(
            child: Text(
              value,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.right,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: valueColor ?? c.text,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildAccountPage(BuildContext context) {
    final c = McColors.of(context);
    final store = _store;
    final isMsa = store.accountType == kAccountMicrosoft;
    final username = store.username.trim().isEmpty
        ? 'Steve'
        : store.username.trim();
    final uuidRaw = isMsa ? '' : offlineUuid(username);
    final uuid = isMsa
        ? '微软正版账户'
        : (uuidRaw.isEmpty ? '—' : formatPlayerUuid(uuidRaw));
    final model = CharacterGenderX.fromWire(store.characterGender) ==
            CharacterGender.female
        ? '纤细'
        : '经典';
    return ColoredBox(
      color: Colors.transparent,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 18, 24, 0),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                TextButton.icon(
                  key: const Key('account_back'),
                  onPressed: _hideAccountPage,
                  icon: Icon(Icons.chevron_left, size: 18, color: c.grassDeep),
                  label: Text(
                    '返回启动页',
                    style: TextStyle(fontSize: 12.5, color: c.grassDeep),
                  ),
                  style: TextButton.styleFrom(
                    padding: const EdgeInsets.symmetric(horizontal: 6),
                    minimumSize: const Size(0, 32),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                ),
                const SizedBox(width: 10),
                Text(
                  '账户与角色',
                  style: TextStyle(
                    fontSize: 22,
                    fontWeight: FontWeight.w800,
                    color: c.text,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    '登录方式、玩家身份与当前外观',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 12, color: c.muted),
                  ),
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 10, 24, 0),
            child: Container(
              decoration: BoxDecoration(
                border: Border(bottom: BorderSide(color: c.line2)),
              ),
              child: Row(
                children: [
                  _accountTopTab(c, '账户', true, null),
                  _accountTopTab(
                    c,
                    '皮肤库',
                    false,
                    () => widget.onNavigate?.call(25),
                  ),
                  _accountTopTab(
                    c,
                    '编辑外观',
                    false,
                    widget.onOpenSkinEdit ?? widget.onOpenSkinCraft,
                  ),
                  _accountTopTab(
                    c,
                    '皮肤工坊',
                    false,
                    widget.onOpenSkinCraft,
                  ),
                ],
              ),
            ),
          ),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(24, 14, 24, 18),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Container(
                    width: 300,
                    padding: const EdgeInsets.fromLTRB(18, 22, 18, 18),
                    decoration: BoxDecoration(
                      gradient: const LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [Color(0xFFF2F7FE), Color(0xFFDDEBFA)],
                      ),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: const Color(0xFFCFE0F5)),
                    ),
                    child: Column(
                      children: [
                        _accountAvatar(),
                        const SizedBox(height: 12),
                        Text(
                          username,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 20,
                            fontWeight: FontWeight.w800,
                            color: c.text,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          isMsa ? '微软正版账户 · Mojang' : '离线角色 · 本地账户',
                          style: TextStyle(fontSize: 12, color: c.muted),
                        ),
                        const SizedBox(height: 16),
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 12),
                          decoration: BoxDecoration(
                            color: Colors.white.withValues(alpha: 0.78),
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: Column(
                            children: [
                              _accountInfoLine(c, '玩家 ID', uuid),
                              Divider(height: 1, color: c.line2),
                              _accountInfoLine(
                                c,
                                '当前皮肤',
                                isMsa ? 'Mojang 正版皮肤' : '本地离线皮肤',
                              ),
                              Divider(height: 1, color: c.line2),
                              _accountInfoLine(c, '角色模型', model),
                              Divider(height: 1, color: c.line2),
                              _accountInfoLine(
                                c,
                                '启动效果',
                                isMsa ? '跟随正版账户' : '已启用离线皮肤',
                                valueColor: const Color(0xFF1F9D55),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 16),
                  Expanded(
                    child: Container(
                      decoration: BoxDecoration(
                        color: c.card,
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: c.line2),
                      ),
                      clipBehavior: Clip.antiAlias,
                      child: SingleChildScrollView(
                        padding: const EdgeInsets.fromLTRB(16, 16, 16, 18),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Text(
                              '登录方式',
                              style: TextStyle(
                                fontSize: 16,
                                fontWeight: FontWeight.w800,
                                color: c.text,
                              ),
                            ),
                            const SizedBox(height: 4),
                            Text(
                              '随时切换离线、外置登录或微软正版账户；凭据不会写入普通配置文件。',
                              style: TextStyle(fontSize: 12, color: c.muted),
                            ),
                            const SizedBox(height: 12),
                            AccountSection(
                              c: c,
                              store: store,
                              onChanged: () {
                                if (mounted) setState(() {});
                              },
                              onOpenSkinManager: () =>
                                  widget.onNavigate?.call(25),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _accountTopTab(
    McColors c,
    String label,
    bool active,
    VoidCallback? onTap,
  ) {
    return InkWell(
      key: Key('account_tab_$label'),
      onTap: onTap,
      borderRadius: BorderRadius.circular(6),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(2, 8, 22, 8),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              label,
              style: TextStyle(
                fontSize: 13.5,
                fontWeight: active ? FontWeight.w700 : FontWeight.w500,
                color: active ? c.grassDeep : c.muted,
              ),
            ),
            const SizedBox(height: 6),
            Container(
              height: 2,
              width: 26,
              color: active ? c.grassDeep : Colors.transparent,
            ),
          ],
        ),
      ),
    );
  }
}