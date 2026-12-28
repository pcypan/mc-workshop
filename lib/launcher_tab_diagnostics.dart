// ignore_for_file: invalid_use_of_protected_member
// part of 同一 library：实例工作台「诊断」三页签（效果图 08 / 09）。
// Mod 体检走与独立体检页相同的 isolate 扫描；游戏日志 / 崩溃分析复用已有状态。
part of 'launcher_tab.dart';

extension _LauncherDiagnostics on LauncherTabState {
  // ---------------------------------------------------------------------------
  // 公共：页签条 + 右上动作
  // ---------------------------------------------------------------------------

  Widget _workspaceDiagnosticsPage(McColors c) {
    Widget pill(String label, bool active, VoidCallback onTap, {Key? key}) {
      return Padding(
        padding: const EdgeInsets.only(right: 6),
        child: InkWell(
          key: key,
          borderRadius: BorderRadius.circular(8),
          onTap: onTap,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
            decoration: BoxDecoration(
              color: active ? c.grassSoft : Colors.transparent,
              borderRadius: BorderRadius.circular(8),
            ),
            child: Text(
              label,
              style: TextStyle(
                fontSize: 12.5,
                color: active ? c.grassDeep : c.text2,
                fontWeight: active ? FontWeight.w700 : FontWeight.w500,
              ),
            ),
          ),
        ),
      );
    }

    final tab = _workspaceDiagTab;
    final actions = <Widget>[];
    if (tab == 0) {
      actions.addAll([
        _diagAction(
          c,
          key: const Key('workspace_diag_rescan'),
          icon: Icons.refresh_rounded,
          label: _wsHealthScanning ? '体检中…' : '重新体检',
          primary: true,
          onTap: _wsHealthScanning
              ? null
              : () => _ensureWorkspaceHealthScan(force: true),
        ),
        const SizedBox(width: 6),
        _diagAction(
          c,
          key: const Key('workspace_diag_open_mods'),
          icon: Icons.folder_open_outlined,
          label: '打开 mods',
          onTap: () => LauncherTabState._openPath(_wsHealthModsDir()),
        ),
      ]);
    } else if (tab == 1) {
      actions.addAll([
        _diagAction(
          c,
          key: const Key('workspace_diag_import_log'),
          icon: Icons.download_outlined,
          label: '导入日志 / zip',
          primary: true,
          onTap: _importCrashLog,
        ),
        const SizedBox(width: 6),
        _diagAction(
          c,
          key: const Key('workspace_diag_open_latest'),
          icon: Icons.description_outlined,
          label: '打开 latest.log',
          onTap: _openLatestLog,
        ),
        const SizedBox(width: 6),
        _diagAction(
          c,
          key: const Key('workspace_diag_copy_diag'),
          icon: Icons.copy_all_outlined,
          label: '复制诊断信息',
          onTap: _copyDiagnostic,
        ),
      ]);
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            pill(
              'Mod 体检',
              tab == 0,
              () {
                if (_workspaceDiagTab != 0) {
                  setState(() => _workspaceDiagTab = 0);
                }
                _ensureWorkspaceHealthScan();
              },
              key: const Key('workspace_diag_health'),
            ),
            pill(
              '游戏日志',
              tab == 1,
              () => setState(() => _workspaceDiagTab = 1),
              key: const Key('workspace_diag_log'),
            ),
            pill(
              '崩溃分析',
              tab == 2,
              () => setState(() => _workspaceDiagTab = 2),
              key: const Key('workspace_diag_crash'),
            ),
            const Spacer(),
            ...actions,
          ],
        ),
        const SizedBox(height: 10),
        Expanded(
          child: IndexedStack(
            index: tab,
            children: [
              _workspaceHealthBody(c),
              _workspaceLogBody(c),
              _crashPanel(c),
            ],
          ),
        ),
      ],
    );
  }

  Widget _diagAction(
    McColors c, {
    Key? key,
    required IconData icon,
    required String label,
    required VoidCallback? onTap,
    bool primary = false,
  }) {
    final enabled = onTap != null;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        key: key,
        borderRadius: BorderRadius.circular(8),
        onTap: onTap,
        child: Container(
          height: 34,
          padding: const EdgeInsets.symmetric(horizontal: 12),
          decoration: BoxDecoration(
            color: primary ? c.grassSoft : Colors.transparent,
            borderRadius: BorderRadius.circular(8),
            border: primary ? null : Border.all(color: c.line2),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                icon,
                size: 15,
                color: enabled
                    ? (primary ? c.grassDeep : c.text2)
                    : c.muted.withValues(alpha: 0.5),
              ),
              const SizedBox(width: 6),
              Text(
                label,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: primary ? FontWeight.w600 : FontWeight.w500,
                  color: enabled
                      ? (primary ? c.grassDeep : c.text2)
                      : c.muted.withValues(alpha: 0.5),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // 08：Mod 体检
  // ---------------------------------------------------------------------------

  String _wsHealthModsDir() {
    final inst = _instance;
    final base = _store.minecraftDir;
    if (inst == null) return '$base${Platform.pathSeparator}mods';
    // 与模组页 / 启动链路保持同一口径（自包含整合包实例的 mods 不在 versions 下）。
    return instanceModsDir(
      inst,
      isolation: _store.isolationFor(inst.id, root: inst.gameRoot),
    );
  }

  String _wsHealthKeyNow() {
    final inst = _instance;
    if (inst == null) return '';
    final iso = versionIsolationForUi;
    return '${inst.id}|${inst.mcVersion}|${inst.loader}|$iso|'
        '${inst.gameRoot}|${_store.minecraftDir}|${_wsHealthModsDir()}';
  }

  void _ensureWorkspaceHealthScan({bool force = false}) {
    final inst = _instance;
    if (inst == null) return;
    final key = _wsHealthKeyNow();
    if (!force && _wsHealthScanning) return;
    if (!force && _wsHealthKey == key && _wsHealthReport != null) return;
    _runWorkspaceHealthScan(key, inst);
  }

  Future<void> _runWorkspaceHealthScan(String key, InstanceInfo inst) async {
    final modsDir = _wsHealthModsDir();
    final mcVersion = inst.mcVersion;
    final loader = inst.loader;
    setState(() {
      _wsHealthScanning = true;
      _wsHealthKey = key;
      _wsHealthReport = null;
      _wsHealthGraph = null;
      _wsHealthElapsedMs = 0;
    });
    final sw = Stopwatch()..start();
    try {
      final result = await scanModHealthInIsolate(modsDir, mcVersion, loader);
      sw.stop();
      if (!mounted || _wsHealthKey != key) return;
      setState(() {
        _wsHealthReport = result.report;
        _wsHealthGraph = result.graph;
        _wsHealthScanning = false;
        _wsHealthElapsedMs = sw.elapsedMilliseconds;
      });
      widget.onLog('Mod 体检完成：${result.report.enabledMods} 个 mod，'
          '${result.report.errors} 项错误 / ${result.report.warnings} 项警告');
    } catch (e) {
      sw.stop();
      if (!mounted || _wsHealthKey != key) return;
      setState(() => _wsHealthScanning = false);
      widget.onWarn('Mod 体检失败：$e');
    }
  }

  int _healthScore(ModHealthReport r, int problems) {
    // 按问题占比折算（而不是每个问题固定扣 15 分），避免大型整合包动辄 0 分。
    final enabled = r.enabledMods > 0 ? r.enabledMods : r.totalMods;
    final ratio = enabled > 0 ? problems / enabled : 0.0;
    return (100 - (ratio * 60).round()).clamp(0, 100);
  }

  String _shortModsDir(String dir) {
    final parts = dir.split(RegExp(r'[\\/]'));
    if (parts.length <= 3) return dir;
    return '…${Platform.pathSeparator}${parts.sublist(parts.length - 2).join(Platform.pathSeparator)}';
  }

  Widget _workspaceHealthBody(McColors c) {
    final report = _wsHealthReport;
    if (_wsHealthScanning) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const CircularProgressIndicator(),
            const SizedBox(height: 12),
            Text(
              '后台扫描中（读取 jar 元数据）…',
              style: TextStyle(fontSize: 12, color: c.muted),
            ),
          ],
        ),
      );
    }
    if (report == null) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.health_and_safety_outlined, size: 44, color: c.muted),
            const SizedBox(height: 12),
            Text(
              '尚未体检',
              style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: c.text),
            ),
            const SizedBox(height: 10),
            _diagAction(
              c,
              icon: Icons.refresh_rounded,
              label: '开始体检',
              primary: true,
              onTap: () => _ensureWorkspaceHealthScan(force: true),
            ),
          ],
        ),
      );
    }
    final graph = _wsHealthGraph;
    final issues = report.issues;
    final problems = issues
        .where((i) =>
            i.level == ModIssueLevel.error || i.level == ModIssueLevel.warning)
        .length;
    final score = _healthScore(report, problems);
    final scoreColor = score >= 85
        ? c.grass
        : score >= 60
            ? c.gold
            : c.red;

    final leftCard = Container(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 14),
      decoration: BoxDecoration(
        color: c.card,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: c.line2),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
            decoration: BoxDecoration(
              color: c.grassSoft.withValues(alpha: 0.55),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Row(
              children: [
                Container(
                  width: 62,
                  height: 62,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: c.card,
                    border: Border.all(color: scoreColor, width: 5),
                  ),
                  child: Text(
                    '$score',
                    style: TextStyle(
                      fontSize: 22,
                      fontWeight: FontWeight.w800,
                      color: scoreColor,
                    ),
                  ),
                ),
                const SizedBox(width: 16),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        problems == 0
                            ? '${report.totalMods} 个 Mod，未发现需要处理的问题'
                            : '${report.totalMods} 个 Mod，发现 $problems 个需要处理的问题',
                        style: TextStyle(
                          fontSize: 14.5,
                          fontWeight: FontWeight.w700,
                          color: c.text,
                        ),
                      ),
                      const SizedBox(height: 5),
                      Text(
                        '扫描目录：${_shortModsDir(_wsHealthModsDir())} · '
                        '耗时 ${(_wsHealthElapsedMs / 1000).toStringAsFixed(1)} 秒',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 11.5, color: c.muted),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 14),
          Row(
            children: [
              Text(
                '问题与建议',
                style: TextStyle(
                  fontSize: 13.5,
                  fontWeight: FontWeight.w700,
                  color: c.text,
                ),
              ),
              const Spacer(),
              Text('按严重程度排序',
                  style: TextStyle(fontSize: 11.5, color: c.muted)),
            ],
          ),
          const SizedBox(height: 10),
          Expanded(
            child: issues.isEmpty
                ? Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.verified_outlined, size: 44, color: c.grass),
                        const SizedBox(height: 10),
                        Text(
                          '未发现明显问题',
                          style: TextStyle(
                            fontSize: 14.5,
                            fontWeight: FontWeight.w600,
                            color: c.text,
                          ),
                        ),
                        const SizedBox(height: 6),
                        Text(
                          '扫描 ${report.enabledMods} 个 mod，版本与前置检查均通过',
                          style: TextStyle(fontSize: 12, color: c.muted),
                        ),
                      ],
                    ),
                  )
                : ListView.builder(
                    padding: EdgeInsets.zero,
                    itemCount: issues.length,
                    itemBuilder: (ctx, i) => _healthIssueCard(c, issues[i], i),
                  ),
          ),
        ],
      ),
    );

    final rightCard = Container(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 14),
      decoration: BoxDecoration(
        color: c.card,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: c.line2),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            '依赖关系与摘要',
            style: TextStyle(
              fontSize: 13.5,
              fontWeight: FontWeight.w700,
              color: c.text,
            ),
          ),
          const SizedBox(height: 3),
          Text(
            '只展示存在依赖链的 Mod 和异常项。',
            style: TextStyle(fontSize: 11.5, color: c.muted),
          ),
          const SizedBox(height: 10),
          Expanded(
            child: SingleChildScrollView(
              child: Column(
                children: _dependencySummaryRows(c, report, graph),
              ),
            ),
          ),
          Divider(height: 1, color: c.line2),
          const SizedBox(height: 12),
          Text(
            '处理方式',
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w700,
              color: c.text,
            ),
          ),
          const SizedBox(height: 8),
          _healthNote(c, '1', '缺失前置可带关键词跳到下载中心，并保留当前筛选版本。'),
          _healthNote(c, '2', '重复 Mod 可在模组页禁用或移到回收站，不会直接删除文件。'),
          _healthNote(c, '3', '版本或加载器不符会给出支持的版本范围。'),
        ],
      ),
    );

    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(flex: 11, child: leftCard),
        const SizedBox(width: 14),
        Expanded(flex: 8, child: rightCard),
      ],
    );
  }

  Widget _healthIssueCard(McColors c, ModIssue issue, int index) {
    final isError = issue.level == ModIssueLevel.error;
    final isWarn = issue.level == ModIssueLevel.warning;
    final toneColor = isError
        ? c.red
        : isWarn
            ? c.gold
            : c.muted;
    final actionLabel = issue.kind == ModIssueKind.duplicate
        ? '处理'
        : issue.kind == ModIssueKind.missingDependency &&
                issue.searchQuery.isNotEmpty
            ? '去下载'
            : '查看';
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.fromLTRB(12, 10, 10, 10),
      decoration: BoxDecoration(
        color: isError
            ? c.red.withValues(alpha: 0.045)
            : isWarn
                ? c.gold.withValues(alpha: 0.06)
                : c.card,
        borderRadius: BorderRadius.circular(9),
        border: Border.all(
          color: isError
              ? c.red.withValues(alpha: 0.28)
              : isWarn
                  ? c.gold.withValues(alpha: 0.32)
                  : c.line2,
        ),
      ),
      child: Row(
        children: [
          Container(
            width: 30,
            height: 30,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: toneColor.withValues(alpha: 0.14),
            ),
            child: Icon(
              isError
                  ? Icons.close_rounded
                  : isWarn
                      ? Icons.priority_high_rounded
                      : Icons.info_outline,
              size: 16,
              color: toneColor,
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  issue.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w700,
                    color: c.text,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  issue.detail,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 11, color: c.text2, height: 1.4),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          InkWell(
            key: Key('ws_issue_action_$index'),
            borderRadius: BorderRadius.circular(7),
            onTap: () {
              if (issue.kind == ModIssueKind.missingDependency &&
                  issue.searchQuery.isNotEmpty) {
                widget.onSearchMod?.call(issue.searchQuery);
              } else {
                // 重复 / 版本 / 加载器问题都回模组页处理，文件不会被自动删除。
                _selectWorkspaceTab(0);
              }
            },
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
              decoration: BoxDecoration(
                color: c.card,
                borderRadius: BorderRadius.circular(7),
                border: Border.all(color: c.line),
              ),
              child: Text(
                actionLabel,
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w600,
                  color: c.grassDeep,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _healthNote(McColors c, String n, String text) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 7),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 18,
            height: 18,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: c.grassSoft,
              shape: BoxShape.circle,
            ),
            child: Text(
              n,
              style: TextStyle(
                fontSize: 10,
                fontWeight: FontWeight.w700,
                color: c.grassDeep,
              ),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              text,
              style: TextStyle(fontSize: 11.5, color: c.text2, height: 1.45),
            ),
          ),
        ],
      ),
    );
  }

  List<Widget> _dependencySummaryRows(
    McColors c,
    ModHealthReport report,
    ModDependencyGraph? graph,
  ) {
    final rows = <Widget>[];
    final nodes = [...?graph?.nodes];
    // 缺前置 / 禁用 / 存在依赖链的优先展示；纯孤立 Mod 不占摘要空间。
    bool relevant(ModDependencyNode n) =>
        n.missingDependencies.isNotEmpty ||
        n.dependencies.isNotEmpty ||
        n.dependedBy.isNotEmpty ||
        !n.enabled;
    nodes.removeWhere((n) => !relevant(n));
    nodes.sort((a, b) {
      final am = a.missingDependencies.isNotEmpty ? 0 : 1;
      final bm = b.missingDependencies.isNotEmpty ? 0 : 1;
      if (am != bm) return am - bm;
      return a.displayName.compareTo(b.displayName);
    });
    const maxRows = 8;
    for (final n in nodes.take(maxRows)) {
      final String status;
      final Color color;
      if (n.missingDependencies.isNotEmpty) {
        status = '缺少 ${n.missingDependencies.join('、')}';
        color = c.red;
      } else if (!n.enabled) {
        status = '已禁用';
        color = c.muted;
      } else if (n.dependedBy.isNotEmpty) {
        final who = n.dependedBy.take(2).join('、');
        status = '被 $who 依赖 · 正常';
        color = c.muted;
      } else {
        final deps = n.dependencies.keys.take(2).join('、');
        status = '依赖 $deps · 正常';
        color = c.muted;
      }
      rows.add(_depRow(c, n.displayName, status, color));
    }
    // 重复安装 / 版本或加载器不符等异常汇总在依赖摘要后面。
    for (final issue in report.issues) {
      if (issue.kind == ModIssueKind.missingDependency ||
          issue.kind == ModIssueKind.disabled) {
        continue;
      }
      final name = issue.modFileName.isNotEmpty
          ? issue.modFileName
          : issue.title;
      rows.add(_depRow(c, name, issue.title, c.red));
    }
    if (rows.isEmpty) {
      rows.add(Padding(
        padding: const EdgeInsets.symmetric(vertical: 18),
        child: Text(
          '没有需要关注的依赖链或异常项。',
          style: TextStyle(fontSize: 12, color: c.muted),
        ),
      ));
    }
    return rows;
  }

  Widget _depRow(McColors c, String name, String status, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 10),
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: c.line2.withValues(alpha: 0.6))),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            flex: 4,
            child: Text(
              name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
                color: c.text,
              ),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            flex: 6,
            child: Text(
              status,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.right,
              style: TextStyle(fontSize: 11.5, color: color),
            ),
          ),
        ],
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // 09：游戏日志
  // ---------------------------------------------------------------------------

  Future<void> _openLatestLog() async {
    final sep = Platform.pathSeparator;
    final latest = '${_store.minecraftDir}${sep}logs${sep}latest.log';
    if (await File(latest).exists()) {
      LauncherTabState._openPath(latest);
    } else {
      LauncherTabState._openPath('${_store.minecraftDir}${sep}logs');
    }
  }

  Future<void> _copyKeyLogs() async {
    final lines = _logLines;
    final key = lines.where((l) {
      final u = l.toUpperCase();
      return u.contains('ERROR') || u.contains('WARN') || u.contains('FATAL');
    }).toList();
    final text = (key.isEmpty ? lines : key).take(40).join('\n');
    if (text.isEmpty) {
      widget.onWarn('当前没有可复制的日志。');
      return;
    }
    await Clipboard.setData(ClipboardData(text: text));
    widget.onLog('已复制关键日志（${text.split('\n').length} 行）');
  }

  Widget _workspaceLogBody(McColors c) {
    final all = _logLines;
    final lines = all.length > 14 ? all.sublist(all.length - 14) : all;
    final crashed = _diag?.crashed == true;
    final hasRun = crashed || all.isNotEmpty || _diag != null;
    final phaseLabel = _phase != GamePhase.idle ? _phase.label : '空闲';
    final logTitle = selectedInstanceTitle;

    final leftCard = Container(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
      decoration: BoxDecoration(
        color: c.card,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: c.line2),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            '游戏日志',
            style: TextStyle(
              fontSize: 14.5,
              fontWeight: FontWeight.w700,
              color: c.text,
            ),
          ),
          const SizedBox(height: 3),
          Text(
            '${logTitle.isEmpty ? '当前实例' : logTitle} · '
            '当前阶段 $phaseLabel · ${all.isEmpty ? '尚未捕获输出' : '已捕获 ${all.length} 行'}',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 11.5, color: c.muted),
          ),
          const SizedBox(height: 12),
          Container(
            height: 190,
            padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
            decoration: BoxDecoration(
              color: const Color(0xFF0F1E2E),
              borderRadius: BorderRadius.circular(9),
            ),
            child: lines.isEmpty
                ? Text(
                    '尚无启动日志。点击「再启动一次」后，最近一次启动输出会显示在这里。',
                    style: McColors.mono.copyWith(
                      fontSize: 11.5,
                      color: const Color(0xFF9FB3C8),
                      height: 1.6,
                    ),
                  )
                : SingleChildScrollView(
                    reverse: true,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        for (final line in lines)
                          Padding(
                            padding: const EdgeInsets.only(bottom: 3),
                            child: Text(
                              line,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: McColors.mono.copyWith(
                                fontSize: 11.5,
                                height: 1.5,
                                color: line.toUpperCase().contains('ERROR') ||
                                        line.toUpperCase().contains('FATAL')
                                    ? const Color(0xFFFF9E9E)
                                    : line.toUpperCase().contains('WARN')
                                        ? const Color(0xFFFFD180)
                                        : const Color(0xFFB9CBDD),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              _diagAction(
                c,
                key: const Key('workspace_log_rerun'),
                icon: _running
                    ? Icons.stop_circle_outlined
                    : Icons.play_arrow_rounded,
                label: _running ? '停止游戏' : '再启动一次',
                primary: true,
                onTap: () => _running ? _stopGame() : quickLaunch(),
              ),
              const SizedBox(width: 6),
              _diagAction(
                c,
                key: const Key('workspace_log_copy'),
                icon: Icons.copy_all_outlined,
                label: '复制关键日志',
                onTap: _copyKeyLogs,
              ),
              const SizedBox(width: 6),
              _diagAction(
                c,
                key: const Key('workspace_log_open_dir'),
                icon: Icons.folder_open_outlined,
                label: '打开日志目录',
                onTap: () => LauncherTabState._openPath(
                  '${_store.minecraftDir}${Platform.pathSeparator}logs',
                ),
              ),
            ],
          ),
        ],
      ),
    );

    final conclusionColor = crashed
        ? c.red
        : hasRun
            ? c.grass
            : c.muted;
    final conclusionBg = crashed
        ? c.red.withValues(alpha: 0.08)
        : hasRun
            ? c.grass.withValues(alpha: 0.10)
            : c.line2.withValues(alpha: 0.35);
    final conclusionTitle = crashed
        ? '最近一次启动异常'
        : hasRun
            ? '最近一次启动正常'
            : '尚无启动记录';
    final conclusionSub = crashed
        ? (_diag?.headline ?? '检测到异常退出，请查看崩溃分析。')
        : hasRun
            ? '没有崩溃报告，也没有缺失前置。'
            : '启动一次后这里会给出启动结论与崩溃原因。';

    Widget diagRow(String title, String trailing, VoidCallback? onTap, {Key? key}) {
      return InkWell(
        key: key,
        borderRadius: BorderRadius.circular(6),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 11),
          decoration: BoxDecoration(
            border: Border(
              bottom: BorderSide(color: c.line2.withValues(alpha: 0.6)),
            ),
          ),
          child: Row(
            children: [
              Text(
                title,
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                  color: c.text,
                ),
              ),
              const Spacer(),
              Text(trailing, style: TextStyle(fontSize: 11.5, color: c.muted)),
            ],
          ),
        ),
      );
    }

    final rightCard = Container(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
      decoration: BoxDecoration(
        color: c.card,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: c.line2),
      ),
      child: SingleChildScrollView(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              '启动结论',
              style: TextStyle(
                fontSize: 14.5,
                fontWeight: FontWeight.w700,
                color: c.text,
              ),
            ),
            const SizedBox(height: 3),
            Text(
              '当前没有发现异常退出或需要自动修复的问题。',
              style: TextStyle(fontSize: 11.5, color: c.muted),
            ),
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.fromLTRB(14, 14, 14, 14),
              decoration: BoxDecoration(
                color: conclusionBg,
                borderRadius: BorderRadius.circular(10),
              ),
              child: Row(
                children: [
                  Container(
                    width: 44,
                    height: 44,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: c.card,
                      border: Border.all(color: conclusionColor, width: 3),
                    ),
                    child: Icon(
                      crashed ? Icons.priority_high_rounded : Icons.check_rounded,
                      size: 22,
                      color: conclusionColor,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          conclusionTitle,
                          style: TextStyle(
                            fontSize: 13.5,
                            fontWeight: FontWeight.w700,
                            color: c.text,
                          ),
                        ),
                        const SizedBox(height: 3),
                        Text(
                          conclusionSub,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: 11.5, color: c.text2),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 14),
            Text(
              '可用诊断',
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w700,
                color: c.text,
              ),
            ),
            const SizedBox(height: 4),
            diagRow(
              '崩溃分析',
              crashed ? '检测到异常' : '无崩溃记录',
              () => setState(() => _workspaceDiagTab = 2),
              key: const Key('workspace_log_to_crash'),
            ),
            diagRow(
              '导入旧日志',
              '支持 .log / .txt / .zip',
              _importCrashLog,
              key: const Key('workspace_log_import'),
            ),
            diagRow(
              '复制诊断信息',
              '实例、Java、启动参数',
              _copyDiagnostic,
              key: const Key('workspace_log_copy_diag'),
            ),
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.fromLTRB(12, 9, 12, 9),
              decoration: BoxDecoration(
                color: c.grassSoft.withValues(alpha: 0.55),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Row(
                children: [
                  Icon(Icons.info_outline, size: 15, color: c.grassDeep),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      '若之后异常退出，这里会显示崩溃原因、相关 Mod 和可执行的操作。',
                      style: TextStyle(fontSize: 11.5, color: c.text2, height: 1.4),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );

    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(flex: 11, child: leftCard),
        const SizedBox(width: 14),
        Expanded(flex: 8, child: rightCard),
      ],
    );
  }
}