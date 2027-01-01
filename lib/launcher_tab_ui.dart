// ignore_for_file: invalid_use_of_protected_member
// part of 同一 library：可直接访问 LauncherTabState 的私有成员，
// 调用点写法不变；仅为按职责拆文件，无行为改动。
part of 'launcher_tab.dart';

extension _LauncherUi on LauncherTabState {
  Widget _headBtn(
    BuildContext context, {
    required IconData icon,
    required String label,
    required VoidCallback onTap,
    bool primary = false,
  }) {
    return smallBtn(
      context,
      label: label,
      icon: icon,
      onTap: onTap,
      primary: primary,
    );
  }

  /// 左侧「版本管理」栏：版本管理的唯一入口。
  /// 扫描 / 清空在顶部工具行，条目的选择/收藏/打开/移除/删除走右键菜单。
  /// 分组标签：顺序对应 VersionCategory.values。
  String _libGroupLabel(int g) => switch (g) {
    0 => '收藏',
    1 => '加载器',
    2 => '原版',
    3 => '快照',
    4 => '愚人节',
    5 => '待补全',
    6 => '隐藏',
    _ => '全部分组',
  };

  Widget _gameLibrarySidebar(McColors c) {
    final lib = _store.gameLibrary;
    // 一个整合包只显示一条实例：包内多版本（原版底包 + 加载器版）折叠成
    // 代表版本一行（有加载器优先，否则原版），标题显示整合清单的包名。
    // 玩家自己的多版本目录（无包标签）不受影响，仍是独立实例。
    final visible = collapsePackInstances(
      sortGameLibrary(
        lib.where(
          (e) => _libGroup < 0
              ? !e.hidden
              : categoryOf(e) == VersionCategory.values[_libGroup],
        ),
      ),
    );
    // 计数按折叠后的口径：分母也是折叠后的全库条数，否则会显示「1/3 个」
    // 这种「只看到一行却说有好几个」的错位。
    final foldedTotal = collapsePackInstances(sortGameLibrary(lib)).length;
    // 合并多个游戏根扫描后会有同名版本（都叫 1.20.1）：同名时标题补根目录，
    // 否则列表里两行一模一样、模组数还不同，看着就像隔离串了。
    final nameCount = <String, int>{};
    for (final e in visible) {
      final n = versionFolderName(e);
      nameCount[n] = (nameCount[n] ?? 0) + 1;
    }
    // 折叠后每个整合包只剩一条，groupLibraryRows 的「同包多版本」分支
    // 不再命中，分组标题自然不出现（保留该函数以兼容将来可能的展开视图）。
    final rows = groupLibraryRows(visible);
    final displayRows = visibleLibraryRows(rows);
    return Container(
      width: 232,
      color: c.card2,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 12, 10, 8),
            child: Row(
              children: [
                Icon(Icons.library_books_outlined, size: 14, color: c.grass),
                const SizedBox(width: 6),
                Text(
                  '版本管理',
                  style: TextStyle(
                    fontSize: 11,
                    letterSpacing: 1.2,
                    color: c.muted,
                  ),
                ),
                const Spacer(),
                Text(
                  '${visible.length}/$foldedTotal 个',
                  style: TextStyle(fontSize: 11, color: c.muted),
                ),
              ],
            ),
          ),
          // 整合包安装主入口：放在版本管理栏内固定可见，不随顶部快捷区
          // 横向滚动被挤出屏幕；点开即弹本地整合包装填窗。
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 0, 8, 6),
            child: Tooltip(
              message: '选择本地整合包文件安装，装完自动登记到版本管理',
              child: SizedBox(
                height: 33,
                child: FilledButton.icon(
                  onPressed: widget.onModpackInstall == null
                      ? null
                      : () => widget.onModpackInstall?.call(''),
                  icon: const Icon(Icons.inventory_2_outlined, size: 15),
                  label: const Text(
                    '安装整合包',
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  style: FilledButton.styleFrom(
                    backgroundColor: c.grass,
                    foregroundColor: c.onGrass,
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(6),
                    ),
                  ),
                ),
              ),
            ),
          ),
          // 体检提示条：只在有死记录时出现，不自动删——给「清理」按钮手动触发。
          if (_deadEntryCount > 0)
            Container(
              margin: const EdgeInsets.fromLTRB(8, 0, 8, 6),
              padding: const EdgeInsets.fromLTRB(9, 7, 6, 7),
              decoration: BoxDecoration(
                color: c.red.withValues(alpha: 0.10),
                borderRadius: BorderRadius.circular(6),
                border: Border.all(color: c.red.withValues(alpha: 0.35)),
              ),
              child: Row(
                children: [
                  Icon(Icons.report_problem_outlined, size: 14, color: c.red),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      '有 $_deadEntryCount 个实例存在失效版本'
                      '${_deadInsidePacks > 0 ? '\n其中 $_deadInsidePacks 条在整合包内部，列表只显示代表版本' : ''}'
                      '${_checkingHealth ? '（复检中…）' : '（外接盘插回后可复检）'}',
                      style: TextStyle(fontSize: 10.5, color: c.red),
                      maxLines: 2,
                    ),
                  ),
                  TextButton(
                    onPressed: _checkingHealth ? null : _runLibraryHealthCheck,
                    style: TextButton.styleFrom(
                      padding: const EdgeInsets.symmetric(horizontal: 6),
                      minimumSize: Size.zero,
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                    child: Text(
                      '复检',
                      style: TextStyle(fontSize: 10.5, color: c.text2),
                    ),
                  ),
                  TextButton(
                    onPressed: _cleanMissingEntries,
                    style: TextButton.styleFrom(
                      padding: const EdgeInsets.symmetric(horizontal: 6),
                      minimumSize: Size.zero,
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                    child: Text(
                      '清理',
                      style: TextStyle(fontSize: 10.5, color: c.red),
                    ),
                  ),
                ],
              ),
            ),
          // 扫描 / 清空工具行：原来在底部「版本管理」页签，现并入此处。
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 0, 8, 6),
            child: Row(
              children: [
                _libTool(
                  c,
                  '扫描文件夹',
                  Icons.folder_open_outlined,
                  _scanningGames ? null : _scanGamesFromFolder,
                  label: '扫描',
                ),
                const SizedBox(width: 4),
                _libTool(
                  c,
                  '扫描整盘',
                  Icons.storage_outlined,
                  _scanningGames ? null : _scanGamesFromDrive,
                  label: '整盘',
                ),
                const SizedBox(width: 4),
                _libTool(
                  c,
                  '导入本地 jar+json 成为版本',
                  Icons.input_outlined,
                  _scanningGames ? null : _importCustomVersion,
                  label: '导入',
                ),
                const SizedBox(width: 4),
                _libTool(
                  c,
                  '清空列表',
                  Icons.delete_sweep_outlined,
                  _scanningGames || lib.isEmpty ? null : _clearGameLibrary,
                  label: '清空',
                ),
                const SizedBox(width: 4),
                _libTool(
                  c,
                  '整理磁盘',
                  Icons.cleaning_services_outlined,
                  _scanningGames ? null : _auditGameDir,
                  label: '整理',
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 0, 8, 6),
            child: SizedBox(
              height: 30,
              child: DropdownButton<int>(
                value: _libGroup,
                isDense: true,
                isExpanded: true,
                items: [
                  DropdownMenuItem(
                    value: -1,
                    child: Text(
                      '全部分组（不含隐藏）',
                      style: TextStyle(fontSize: 11, color: c.text2),
                    ),
                  ),
                  for (var i = 0; i < VersionCategory.values.length; i++)
                    DropdownMenuItem(
                      value: i,
                      child: Text(
                        _libGroupLabel(i),
                        style: TextStyle(fontSize: 11, color: c.text2),
                      ),
                    ),
                ],
                onChanged: (v) => setState(() => _libGroup = v ?? -1),
              ),
            ),
          ),
          if (_scanningGames)
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 0, 10, 6),
              child: Row(
                children: [
                  SizedBox(
                    width: 12,
                    height: 12,
                    child: CircularProgressIndicator(
                      strokeWidth: 1.6,
                      color: c.grass,
                    ),
                  ),
                  const SizedBox(width: 7),
                  Expanded(
                    child: Text(
                      _scanMessage.isEmpty ? '正在扫描…' : _scanMessage,
                      style: TextStyle(fontSize: 10.5, color: c.muted),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
              ),
            ),
          Expanded(
            child: _scanningGames && lib.isEmpty
                ? Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 16,
                    ),
                    child: Text(
                      _scanMessage.isEmpty ? '正在扫描…' : _scanMessage,
                      style: TextStyle(
                        fontSize: 11,
                        color: c.muted,
                        height: 1.5,
                      ),
                    ),
                  )
                : visible.isEmpty
                ? McEmpty(
                    lib.isEmpty
                        ? '还没有扫描到游戏\n点上方「选择扫描目录」，\n选中文件夹或盘符即自动扫描'
                        : '这个分组里还没有版本',
                    icon: Icons.library_books_outlined,
                  )
                : ListView.builder(
                    padding: const EdgeInsets.only(bottom: 8),
                    itemCount: displayRows.length,
                    itemBuilder: (ctx, i) {
                      final row = displayRows[i];
                      if (row is PackGroupRow) {
                        final members = visible
                            .where((e) => e.packLabel == row.pack)
                            .toList();
                        final current = members
                            .where(_isEntrySelected)
                            .toList();
                        // 不折叠：标题只是分组标签，不带展开/收起动作。
                        return _packGroupHeader(
                          c,
                          row,
                          expanded: true,
                          selectedTitle: current.isEmpty
                              ? ''
                              : versionFolderName(current.first),
                        );
                      }
                      final e = (row as EntryRow).entry;
                      return _gameLibraryTile(
                        c,
                        e,
                        _isEntrySelected(e),
                        dup: (nameCount[versionFolderName(e)] ?? 0) > 1,
                      );
                    },
                  ),
          ),
          Divider(height: 1, color: c.line2),
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  lib.isEmpty
                      ? '扫描结果自动保存在本机'
                      : '点选启动 · 右键管理 · ${_javas.length} 个 Java',
                  style: TextStyle(fontSize: 10.5, color: c.muted),
                ),
                const SizedBox(height: 4),
                InkWell(
                  onTap: _pickMinecraftDir,
                  borderRadius: BorderRadius.circular(4),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.folder_open_outlined,
                        size: 12,
                        color: c.text2,
                      ),
                      const SizedBox(width: 5),
                      Text(
                        '指定游戏目录',
                        style: TextStyle(fontSize: 10.5, color: c.text2),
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

  /// 版本管理条目在「悬停 / 按下」时的背景色：由 [on]（选中）与
  /// [hovered]/[pressed] 决定。按下比悬停更深一档，点击的反馈才有层次。
  ///
  /// 选中项不再用偏灰的 grassSoft——它叠在 card2 上几乎看不出差别；
  /// 改成把强调色按透明度叠在列表底色上，浅深主题都成立。
  static Color _libraryTileBg(
    McColors c, {
    required bool on,
    required bool hovered,
    required bool pressed,
  }) {
    if (on) {
      // 选中态：按住时再压深一点，松开回到基础选中色。
      final a = pressed ? 0.42 : (hovered ? 0.36 : 0.30);
      return Color.alphaBlend(c.grassDeep.withValues(alpha: a), c.card2);
    }
    if (pressed) {
      return Color.alphaBlend(c.grassDeep.withValues(alpha: 0.26), c.card2);
    }
    if (hovered) {
      return Color.alphaBlend(c.grassDeep.withValues(alpha: 0.14), c.card2);
    }
    return Colors.transparent;
  }
}

/// 版本管理条目的点击外壳：管悬停/按下/选中的背景色，并把背景色传给
/// body 去铺在装饰上（所以 body 不自己画背景）。
class _LibraryTileShell extends StatefulWidget {
  const _LibraryTileShell({
    required this.c,
    required this.selected,
    required this.onTap,
    required this.onSecondaryTapDown,
    required this.builder,
  });

  final McColors c;
  final bool selected;
  final VoidCallback onTap;
  final GestureTapDownCallback onSecondaryTapDown;
  final Widget Function(Color bg) builder;

  @override
  State<_LibraryTileShell> createState() => _LibraryTileShellState();
}

class _LibraryTileShellState extends State<_LibraryTileShell> {
  bool _hover = false;
  bool _down = false;

  @override
  Widget build(BuildContext context) {
    final c = widget.c;
    final bg = _LauncherUi._libraryTileBg(
      c,
      on: widget.selected,
      hovered: _hover,
      pressed: _down,
    );
    final child = widget.builder(bg);
    // 左键自己处理（支持按下态），右键透传（右键菜单）。
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() {
        _hover = false;
        _down = false;
      }),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapDown: (_) => setState(() => _down = true),
        onTapUp: (_) => setState(() => _down = false),
        onTapCancel: () => setState(() => _down = false),
        onTap: widget.onTap,
        onSecondaryTapDown: widget.onSecondaryTapDown,
        child: child,
      ),
    );
  }
}
