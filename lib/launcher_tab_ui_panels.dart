// ignore_for_file: invalid_use_of_protected_member
// part of 同一 library：可直接访问 LauncherTabState 的私有成员，
// 调用点写法不变；仅为按职责拆文件，无行为改动。
part of 'launcher_tab.dart';

extension _LauncherUiPanels on LauncherTabState {
  /// 下划线式页签：视觉更轻，7 个页签内容全部保留（index 与 _subBody 对应）。
  /// 版本管理已并入左侧版本栏，这里不再单独占一个页签。
  Widget _subTabs(McColors c) {
    const labels = ['设置', '模组', '日志', '崩溃'];
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 0),
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: c.line2)),
      ),
      // 窄窗下 7 个子页签可横向滚动，避免把整页撑破或挤成两行。
      child: SingleChildScrollView(
        controller: _subTabCtrl,
        scrollDirection: Axis.horizontal,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (var i = 0; i < labels.length; i++) ...[
              InkWell(
                onTap: () => setState(() => _sub = i),
                child: Container(
                  padding: const EdgeInsets.only(bottom: 9),
                  decoration: BoxDecoration(
                    border: Border(
                      bottom: BorderSide(
                        color: _sub == i ? c.grass : Colors.transparent,
                        width: 2,
                      ),
                    ),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        labels[i],
                        style: TextStyle(
                          fontSize: 12.5,
                          color: _sub == i ? c.grassDeep : c.text2,
                          fontWeight: _sub == i
                              ? FontWeight.w600
                              : FontWeight.normal,
                        ),
                      ),
                      if (i == 1 && _mods.isNotEmpty) ...[
                        const SizedBox(width: 5),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 5,
                            vertical: 1,
                          ),
                          decoration: BoxDecoration(
                            color: c.grassSoft,
                            borderRadius: BorderRadius.circular(4),
                          ),
                          child: Text(
                            '${_mods.length}',
                            style: TextStyle(fontSize: 10, color: c.grassDeep),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
              if (i != labels.length - 1) const SizedBox(width: 18),
            ],
            const SizedBox(width: 12),
            if (_diag?.crashed == true && _sub != 3)
              McPill('上次异常退出', tone: McTone.err),
          ],
        ),
      ),
    );
  }

  /// 多开会话控制条：常驻日志页顶部，显示当前所有额外会话，支持逐个/全部停止。
  Widget _multiSessionBar(McColors c) {
    return Container(
      decoration: BoxDecoration(
        color: c.card,
        border: Border(bottom: BorderSide(color: c.line)),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Icon(Icons.apps, size: 15, color: c.muted),
              const SizedBox(width: 5),
              Text('多开会话', style: TextStyle(fontSize: 12, color: c.text2)),
              const SizedBox(width: 6),
              McPill('${_sessionViews.length} 个', tone: McTone.neutral),
              const Spacer(),
              smallBtn(
                context,
                label: '多开一个',
                icon: Icons.add,
                primary: true,
                onTap: _preparing ? null : _launchAnother,
              ),
              if (_sessionViews.isNotEmpty) ...[
                const SizedBox(width: 6),
                smallBtn(
                  context,
                  label: '关闭全部',
                  icon: Icons.dangerous,
                  danger: true,
                  onTap: _stopAllSessions,
                ),
              ],
            ],
          ),
          if (_sessionViews.isEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                '同时运行多个游戏实例；每个会话用独立 natives 目录，不会互相覆盖。',
                style: TextStyle(fontSize: 10.5, color: c.muted),
              ),
            )
          else
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (final s in _sessionViews)
                    Container(
                      decoration: BoxDecoration(
                        color: c.card2,
                        border: Border.all(color: c.line2),
                        borderRadius: BorderRadius.circular(5),
                      ),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 5,
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.terminal,
                            size: 13,
                            color: s.running ? c.grass : c.muted,
                          ),
                          const SizedBox(width: 5),
                          Text(
                            '${s.id}${s.pid != null ? ' · PID ${s.pid}' : ''}'
                            ' · ${s.phase.label}',
                            style: TextStyle(fontSize: 11, color: c.text2),
                          ),
                          const SizedBox(width: 6),
                          Tooltip(
                            message: '结束会话 ${s.id}（未保存的进度会丢失）',
                            child: smallBtn(
                              context,
                              label: '关闭',
                              icon: Icons.stop_circle_outlined,
                              danger: true,
                              onTap: () => _stopSession(s.id),
                            ),
                          ),
                        ],
                      ),
                    ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  /// 子页同样常驻（IndexedStack）：安装进度、模组滚动位置、日志滚动位置
  /// 在切来切去时都不会丢。IndexedStack 会把 5 个面板都构建一次，
  /// 但只有可见的那个参与布局与绘制，开销可以接受。
  Widget _subBody(McColors c) {
    return IndexedStack(
      index: _sub,
      // 首次点进去才构建子页：安装页会自动拉版本清单、下载中心会自动拉
      // 热门榜，一进游戏中心就全建一遍等于把网络请求都打满。
      children: lazyBuildPages([
        _settingsPanel(c),
        _modsPanel(c),
        _logPanel(c),
        _crashPanel(c),
      ], _builtSubs),
    );
  }

  /// 顶栏“联机”独立页：只显示联机相关内容，但仍复用本 State 的实例、
  /// 离线账号、服务器库与启动流程。原游戏中心内不再保留重复的“联机”子页。
  Widget _buildStandaloneMultiplayer(BuildContext context) {
    final c = McColors.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        McPageHead(
          title: '联机',
          desc: _instance == null
              ? '选择实例后即可加入服务器或与好友联机。'
              : '${_instance!.displayName} · ${_instance!.versionLabel} · ${_instance!.modsEnabled} 个 Mod',
        ),
        Expanded(
          child: MultiplayerPanel(
            key: const ValueKey('standalone_multiplayer'),
            c: c,
            store: _mpStore,
            instance: _instance,
            modsDir: _modsDir,
            gameVersion: _instance?.mcVersion ?? '',
            offlineNickname: _store.username,
            dataDir: widget.cfg.dataDir,
            hasInstance: _instance != null,
            onJoin: joinServer,
            // EasyTier 联机走 LAN 发现路径：quickPlay 直连离线账号必被断连。
            onJoinLan: (address, {forwardPort}) =>
                joinServer(address, viaLan: true, forwardPort: forwardPort),
            lanAddressMode: widget.cfg.lanAddressMode,
            onLanAddressModeChanged: (mode) {
              widget.cfg.lanAddressMode = mode;
              widget.cfg.saveConfig();
            },
            onLog: widget.onLog,
            onWarn: widget.onWarn,
          ),
        ),
      ],
    );
  }

  Widget _settingsPanel(McColors c) {
    return LaunchSettingsPanel(
      c: c,
      store: _store,
      javas: _javas,
      instance: _instance,
      requiredJava: _requiredJava,
      probingJava: _probingJava,
      onChanged: () => setState(() {}),
      // 隔离档位变化必须重算模组页扫描目录，否则游戏中心下载的 Mod
      // 会继续落到旧档位的目录，与当前实例实际读取位置脱节。
      onIsolationChanged: () {
        _loadMods();
      },
      onOpenSkinManager: () => widget.onNavigate?.call(25),
      onProbeJava: _probeJava,
      onJavaPicked: _handleJavaPicked,
      onRepairComponents: _repairInstanceComponents,
      onDownloadJava: _downloadJavaFlow,
    );
  }

  void _handleJavaPicked(String _) {
    if (mounted) setState(() {});
  }

  void _repairInstanceComponents() {
    final inst = _instance;
    if (inst == null) return;
    final found = _store.lastScanEntries
        .where((e) => e.id == inst.id)
        .toList();
    if (found.isEmpty) {
      widget.onWarn('未找到该版本的扫描记录，请在版本列表右键「补全文件」。');
      return;
    }
    _repairVersion(found.first);
  }

  Future<void> _downloadJavaFlow() async {
    final ok = await _confirm(
      '下载 Java $_requiredJava',
      '将下载 Temurin JDK $_requiredJava（约 180–300 MB）。'
          '默认存到数据目录下的 java/ 文件夹；那个目录被系统拒绝写入时会自动换到可写的位置。',
    );
    if (!ok) return;
    final tracker = DownloadManager.instance.startStaged(
      '下载 Java $_requiredJava',
      stages: const ['查询', '下载', '解压', '完成'],
    );
    try {
      setState(() => _prepMsg = '下载 Java $_requiredJava…');
      final r = await downloadJava(
        _requiredJava,
        '${widget.cfg.dataDir}${Platform.pathSeparator}java',
        fallbackRoots: _javaFallbackRoots(),
        flavor: _store.javaFlavor,
        onProgress: (p) {
          tracker.report(p);
          setState(() => _prepMsg = '${p.stage}：${p.message}');
        },
        cancel: () => tracker.cancelled,
        gate: tracker.gate.gate,
      );
      tracker.finish();
      _memoJavaRoot(r.root);
      widget.onLog('Java 已安装：${r.javaExe}');
      await _probeJava();
    } catch (e) {
      tracker.fail(e);
      widget.onWarn('下载 Java 失败：$e');
    } finally {
      if (mounted) setState(() => _prepMsg = '');
    }
  }
}
