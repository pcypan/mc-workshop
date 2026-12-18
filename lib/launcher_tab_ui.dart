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
    final selectedKey = gameKey(_store.minecraftDir, _store.selectedVersion);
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
                            .where((e) => e.key == selectedKey)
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
                        e.key == selectedKey,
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

  Widget _gameLibraryTile(
    McColors c,
    GameScanEntry e,
    bool on, {
    bool dup = false,
  }) {
    return _LibraryTileShell(
      c: c,
      selected: on,
      onTap: () => _selectGame(e),
      onSecondaryTapDown: (d) => _showVersionMenu(e, d.globalPosition),
      builder: (bg) => _gameLibraryTileBody(c, e, on, bg, dup: dup),
    );
  }

  /// 选中条目内部的展示（背景/边框由 [_LibraryTileShell] 负责）。
  Widget _gameLibraryTileBody(
    McColors c,
    GameScanEntry e,
    bool on,
    Color bg, {
    bool dup = false,
  }) {
    final title = versionFolderName(e);
    final rootTag = dup ? _rootLabel(e) : '';
    final health = _entryHealth[e.key] ?? EntryHealth.alive;
    final dead = health != EntryHealth.alive;
    final deadLabel = health == EntryHealth.missing
        ? '目录已不存在'
        : (health == EntryHealth.orphan ? '版本文件缺失' : '');
    final body = Container(
      margin: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      padding: const EdgeInsets.fromLTRB(10, 8, 8, 8),
      decoration: BoxDecoration(
        color: bg,
        // 四边同色——Border + borderRadius 要求边框颜色一致（否则 Flutter
        // 在 paint 时断言失败）；强调整体交给左侧 3.5px 竖条 + 背景色。
        border: on
            ? Border.all(color: c.grassDeep.withValues(alpha: 0.55), width: 1)
            : Border.all(color: Colors.transparent),
        borderRadius: BorderRadius.circular(6),
      ),
      // 左侧强调竖条：单独画，避免异色边框 + borderRadius 断言。
      foregroundDecoration: on
          ? BoxDecoration(
              border: Border(left: BorderSide(color: c.grassDeep, width: 3.5)),
              borderRadius: BorderRadius.circular(6),
            )
          : null,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                e.hidden
                    ? Icons.visibility_off_outlined
                    : (e.isStar
                          ? Icons.star_rounded
                          : (e.launchable
                                ? Icons.sports_esports_outlined
                                : Icons.build_outlined)),
                size: 14,
                color: e.hidden
                    ? c.muted
                    : (on
                          ? c.grass
                          : (e.isStar
                                ? c.gold
                                : (e.launchable ? c.muted : c.red))),
              ),
              const SizedBox(width: 7),
              Expanded(
                child: Text.rich(
                  TextSpan(
                    text: title,
                    children: [
                      if (rootTag.isNotEmpty)
                        TextSpan(
                          text: ' · $rootTag',
                          style: TextStyle(fontSize: 10, color: c.muted),
                        ),
                    ],
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12,
                    color: on ? c.text : c.text2,
                    fontWeight: on ? FontWeight.w600 : FontWeight.w400,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 5),
          Wrap(
            spacing: 5,
            runSpacing: 3,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              // 整合包标题已是包名，不再重复显示 packLabel；下面的
              // loader / MC 版本标签说明这一行实际用哪个内部版本启动。
              if (e.loader.isNotEmpty && e.loader != 'vanilla')
                _miniTag(c, zhLoader(e.loader), c.gold),
              if (e.mcVersion.isNotEmpty)
                _miniTag(c, '${e.mcVersion} 版', c.diamond),
              if (!e.launchable) _miniTag(c, '待补全', c.red),
              if (e.isolated) _miniTag(c, '隔离', c.grass),
              // 体检死标记：整行标灰之外，尾部再明确写出原因。
              if (dead) _miniTag(c, deadLabel, c.red),
              if (e.modsCount > 0)
                Text(
                  // 非隔离就是读根上的 mods，整套游戏共用；标出来才不会
                  // 误以为是「这个版本自己的」——PCL 的版本隔离正是这层含义。
                  // 自包含整合包根共享包根 mods 时同样成立。
                  !e.isolated ? '共享 ${e.modsCount} 个模组' : '${e.modsCount} 个模组',
                  style: TextStyle(fontSize: 9.5, color: c.muted),
                ),
            ],
          ),
        ],
      ),
    );
    // 整条放进外壳的透明度与点击层里：死记录半透明但仍可点（走移除/重定位兜底）。
    return Opacity(opacity: dead ? 0.45 : 1.0, child: body);
  }

  /// 整合包分组标题：同包的多行实例收在它下面，说明这些行来自同一个包，
  /// 不是一个包被装了好几遍。
  /// 整合包折叠标题：一个包在侧栏只占这一行。
  ///
  /// 点一下展开包内版本，再点收起；[selectedTitle] 非空表示当前启动的就是
  /// 这个包里的某个版本——收起状态也能看见是哪一个，不会"看不到自己选的版本"。
  Widget _packGroupHeader(
    McColors c,
    PackGroupRow g, {
    required bool expanded,
    required String selectedTitle,
    VoidCallback? onTap,
  }) {
    final active = selectedTitle.isNotEmpty;
    return InkWell(
      onTap: onTap,
      hoverColor: c.gold.withValues(alpha: 0.12),
      child: Container(
        margin: const EdgeInsets.fromLTRB(8, 3, 8, 2),
        padding: const EdgeInsets.fromLTRB(6, 6, 8, 6),
        decoration: BoxDecoration(
          color: active ? c.gold.withValues(alpha: 0.12) : Colors.transparent,
          border: Border.all(color: active ? c.gold : Colors.transparent),
          borderRadius: BorderRadius.circular(6),
        ),
        child: Row(
          children: [
            // 折叠已取消：分组标签只做归属指示，不画可点的三角。
            Icon(
              onTap == null
                  ? Icons.subdirectory_arrow_right
                  : (expanded
                        ? Icons.keyboard_arrow_down
                        : Icons.keyboard_arrow_right),
              size: 14,
              color: c.gold,
            ),
            const SizedBox(width: 2),
            Icon(Icons.inventory_2_outlined, size: 12, color: c.gold),
            const SizedBox(width: 5),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '整合包 · ${g.pack}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 10.5,
                      letterSpacing: 0.4,
                      color: c.gold,
                    ),
                  ),
                  if (active)
                    Text(
                      '当前 · $selectedTitle',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 9.5, color: c.grass),
                    ),
                ],
              ),
            ),
            const SizedBox(width: 4),
            Text(
              expanded ? '收起' : '${g.count} 个版本',
              style: TextStyle(fontSize: 9.5, color: c.muted),
            ),
          ],
        ),
      ),
    );
  }

  /// 同名版本在标题后补的根目录名：`.minecraft` 本身没区分度，
  /// 取它上一级（例如 PCL 的「电脑端 蛊真人 1.21.1…」）。
  String _rootLabel(GameScanEntry e) {
    var parts = e.root
        .replaceAll('\\', '/')
        .split('/')
        .where((p) => p.isNotEmpty)
        .toList();
    if (parts.isEmpty) return '';
    final last = parts.last.toLowerCase();
    if ((last == '.minecraft' || last == 'minecraft') && parts.length >= 2) {
      parts = parts.sublist(0, parts.length - 1);
    }
    final name = parts.isEmpty ? '' : parts.last;
    return name.length > 16 ? '${name.substring(0, 16)}…' : name;
  }

  Widget _miniTag(McColors c, String text, Color color, {double? maxWidth}) {
    final label = Text(
      text,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(fontSize: 9.5, color: color),
    );
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(3),
      ),
      child: maxWidth == null
          ? label
          : ConstrainedBox(
              constraints: BoxConstraints(maxWidth: maxWidth),
              child: label,
            ),
    );
  }

  /// 版本栏顶部的紧凑工具按钮（扫描 / 清空 / 整理）。
  /// [label] 是按钮上的短文字（默认用 tooltip 全文）；四个按钮挤一行时
  /// 全文放不下会溢出，所以按钮文案用两字缩写，完整说明留在 tooltip。
  Widget _libTool(
    McColors c,
    String tooltip,
    IconData icon,
    VoidCallback? onTap, {
    String? label,
  }) {
    return Expanded(
      child: Tooltip(
        message: tooltip,
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(5),
          child: Container(
            height: 27,
            decoration: BoxDecoration(
              color: c.card,
              border: Border.all(color: c.line2),
              borderRadius: BorderRadius.circular(5),
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(icon, size: 12, color: onTap == null ? c.muted : c.text2),
                const SizedBox(width: 3),
                Flexible(
                  child: Text(
                    label ?? tooltip,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 10,
                      color: onTap == null ? c.muted : c.text2,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// 版本行右键菜单：选择 / 打开文件夹 / 收藏 / 移除 / 删除（红字）。
  /// 平时行上不显示这些按钮，保持版本栏简洁。
  void _showVersionMenu(GameScanEntry e, Offset pos) {
    final c = McColors.of(context);
    final selected =
        e.key == gameKey(_store.minecraftDir, _store.selectedVersion);
    showMenu<String>(
      context: context,
      // 以右键位置弹出。
      position: RelativeRect.fromLTRB(pos.dx, pos.dy, pos.dx, pos.dy),
      items: [
        PopupMenuItem<String>(
          value: 'select',
          enabled: !selected,
          child: _menuRow(
            Icons.play_arrow_rounded,
            selected ? '当前版本' : '选择启动',
            c.grass,
          ),
        ),
        PopupMenuItem<String>(
          value: 'open',
          child: _menuRow(Icons.folder_open_outlined, '打开版本文件夹', c.text2),
        ),
        PopupMenuItem<String>(
          value: 'star',
          child: _menuRow(
            e.isStar ? Icons.star_rounded : Icons.star_border_rounded,
            e.isStar ? '取消收藏' : '收藏',
            c.gold,
          ),
        ),
        PopupMenuItem<String>(
          value: 'copy',
          child: _menuRow(Icons.copy_all_outlined, '复制这个版本', c.text2),
        ),
        PopupMenuItem<String>(
          value: 'rename',
          child: _menuRow(Icons.edit_outlined, '修改显示名', c.text2),
        ),
        PopupMenuItem<String>(
          value: 'repair',
          child: _menuRow(Icons.build_outlined, '补全文件', c.diamond),
        ),
        PopupMenuItem<String>(
          value: 'pack',
          child: _menuRow(Icons.inventory_2_outlined, '打包成整合包', c.grass),
        ),
        PopupMenuItem<String>(
          value: 'hide',
          child: _menuRow(
            e.hidden
                ? Icons.visibility_outlined
                : Icons.visibility_off_outlined,
            e.hidden ? '取消隐藏' : '隐藏版本',
            c.text2,
          ),
        ),
        const PopupMenuDivider(),
        PopupMenuItem<String>(
          value: 'remove',
          child: _menuRow(Icons.close_outlined, '移除（仅列表）', c.text2),
        ),
        PopupMenuItem<String>(
          value: 'delete',
          child: _menuRow(Icons.delete_forever_outlined, '删除（含磁盘文件）', c.red),
        ),
      ],
    ).then((v) {
      if (v == null || !mounted) return;
      switch (v) {
        case 'select':
          _selectGame(e);
        case 'open':
          _openGameFolder(e);
        case 'star':
          _toggleGameStar(e);
        case 'copy':
          _copyGame(e);
        case 'rename':
          _renameGame(e);
        case 'repair':
          _repairVersion(e);
        case 'pack':
          _packGameInstance(e);
        case 'hide':
          _toggleGameHidden(e);
        case 'remove':
          unawaited(_removeGame(e));
        case 'delete':
          _deleteGame(e);
      }
    });
  }

  Widget _menuRow(IconData icon, String label, Color color) {
    return Row(
      children: [
        Icon(icon, size: 15, color: color),
        const SizedBox(width: 10),
        Text(label, style: TextStyle(fontSize: 12.5, color: color)),
      ],
    );
  }

  /// 当前实例大卡：全 App 唯一的启动入口就在这里。
  /// 草绿左边条强调主角地位，状态/标签/信息分层排布。
  Widget _launchCard(McColors c, InstanceInfo? inst) {
    final javaOk = _javas.any((j) => j.major >= _requiredJava);
    final ready = inst != null && javaOk && inst.hasClientJar && !_preparing;
    // 与启动层保持一致：实例单独设置的最大内存优先于全局值。
    final memoryMb =
        (inst != null
            ? _store.peekOverride(inst.id, root: inst.gameRoot)?.maxMemoryMb
            : null) ??
        _store.maxMemoryMb;
    return ClipRRect(
      borderRadius: BorderRadius.circular(10),
      child: Container(
        margin: const EdgeInsets.fromLTRB(16, 14, 16, 0),
        decoration: BoxDecoration(
          color: c.card,
          border: Border.all(color: c.line),
          borderRadius: BorderRadius.circular(10),
        ),
        child: Stack(
          children: [
            // 草绿左边条：用 Stack 叠放并撑满高度，避免 stretch 在无界约束下崩溃。
            Positioned(
              left: 0,
              top: 0,
              bottom: 0,
              child: Container(width: 3, color: c.grass),
            ),
            Row(
              children: [
                const SizedBox(width: 17),
                // 信息列：当前实例 / 状态 / 名称 / 标签 / 概要
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 14),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Text(
                              '当前实例',
                              style: TextStyle(fontSize: 11, color: c.muted),
                            ),
                            const SizedBox(width: 8),
                            if (_preparing)
                              SizedBox(
                                width: 11,
                                height: 11,
                                child: CircularProgressIndicator(
                                  strokeWidth: 1.6,
                                  color: c.diamond,
                                ),
                              )
                            else if (_running)
                              _statusPill(c, '运行中', c.diamond)
                            else if (ready)
                              Tooltip(
                                message:
                                    '已就绪 = 有实例、Java 匹配、客户端 jar 齐全。'
                                    '依赖库是否齐全在启动时体检，缺文件会自动提示补全。',
                                child: _statusPill(c, '已就绪', c.grass),
                              )
                            else
                              _statusPill(c, '待配置', c.gold),
                          ],
                        ),
                        const SizedBox(height: 4),
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                _preparing ? _prepMsg : inst?.id ?? '未选择实例',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 15,
                                  fontWeight: FontWeight.w600,
                                  color: c.text,
                                ),
                              ),
                            ),
                            if (_preparing)
                              ActiveDownloadPauseButton(
                                manager: DownloadManager.instance,
                                fontSize: 12,
                              ),
                          ],
                        ),
                        if (inst != null) ...[
                          const SizedBox(height: 8),
                          Wrap(
                            spacing: 6,
                            children: [
                              if (inst.loader != 'vanilla')
                                _miniTag(c, inst.loader, c.gold),
                              _miniTag(c, inst.mcVersion, c.diamond),
                              _miniTag(
                                c,
                                'Java ${inst.javaMajor > 0 ? inst.javaMajor : '?'}',
                                c.muted,
                              ),
                            ],
                          ),
                        ],
                        const SizedBox(height: 9),
                        Text(
                          inst == null
                              ? '先在左侧选一个实例'
                              : '${inst.modsEnabled} 个模组 · 分配 $memoryMb MB · '
                                    '${_store.minecraftDir.isEmpty ? '未设置目录' : _store.minecraftDir}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: 11.5, color: c.muted),
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                // 唯一的大启动按钮
                Center(child: _bigLaunchBtn(c, inst)),
                const SizedBox(width: 16),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _statusPill(McColors c, String label, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.13),
        borderRadius: BorderRadius.circular(4),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 5,
            height: 5,
            decoration: BoxDecoration(color: color, shape: BoxShape.circle),
          ),
          const SizedBox(width: 5),
          Text(label, style: TextStyle(fontSize: 10.5, color: color)),
        ],
      ),
    );
  }

  /// 三张指标卡：模组数 / 内存 / Java，关键状态一眼可读。
  Widget _metricCards(McColors c, InstanceInfo? inst) {
    final javaOk = _javas.any((j) => j.major >= _requiredJava);
    // 与启动层保持一致：实例单独设置的最大内存优先于全局值。
    final memoryMb =
        (inst != null
            ? _store.peekOverride(inst.id, root: inst.gameRoot)?.maxMemoryMb
            : null) ??
        _store.maxMemoryMb;
    // 区分"本机一个 Java 都没有"和"有 Java 但都低于当前实例要求"，
    // 避免用户明明装了 Java 却看到"缺/未安装"，误以为扫描失败。
    final javaValue = javaOk
        ? '$_requiredJava'
        : (_javas.isEmpty ? '未找到' : _javas.first.major.toString());
    final javaNote = javaOk
        ? '可用'
        : (_javas.isEmpty ? '未安装' : '偏低需 $_requiredJava');
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
      child: Row(
        children: [
          Expanded(
            child: _metricCard(
              c,
              label: '已装模组',
              value: '${inst?.modsEnabled ?? 0}',
              note: '个已启用',
              valueColor: c.grass,
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: _metricCard(
              c,
              label: '内存分配',
              value: '$memoryMb',
              note: 'MB',
              valueColor: c.diamond,
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: _metricCard(
              c,
              label: 'Java 版本',
              value: javaValue,
              note: javaNote,
              // Java 可用时用中性主文本色，避免三张卡全绿导致重点模糊。
              valueColor: javaOk ? c.text : c.gold,
              // 扫把按钮紧贴 Java 版本：一键重新扫描并查看本机所有 Java 清单。
              trailing: InkWell(
                onTap: _scanJavaAndShow,
                borderRadius: BorderRadius.circular(4),
                child: Padding(
                  padding: const EdgeInsets.all(2),
                  child: _probingJava
                      ? SizedBox(
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(
                            strokeWidth: 1.6,
                            color: c.grass,
                          ),
                        )
                      : Icon(
                          Icons.cleaning_services_outlined,
                          size: 15,
                          color: c.grass,
                        ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _metricCard(
    McColors c, {
    required String label,
    required String value,
    required String note,
    Color? valueColor,
    bool warn = false,
    Widget? trailing,
  }) {
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
      decoration: BoxDecoration(
        color: c.card,
        border: Border.all(color: c.line),
        borderRadius: BorderRadius.circular(McShapeTheme.of(context)),
        boxShadow: mcCardShadow(Theme.of(context).brightness),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: TextStyle(fontSize: 11.5, color: c.muted)),
          const SizedBox(height: 2),
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Text(
                value,
                style: TextStyle(
                  fontSize: 22,
                  fontWeight: FontWeight.w700,
                  color: valueColor ?? (warn ? c.gold : c.grass),
                ),
              ),
              const SizedBox(width: 4),
              Flexible(
                child: Text(
                  note,
                  style: TextStyle(fontSize: 11, color: c.muted),
                ),
              ),
              if (trailing != null) ...[const SizedBox(width: 4), trailing],
            ],
          ),
        ],
      ),
    );
  }

  Widget _bigLaunchBtn(McColors c, InstanceInfo? inst) {
    return _PrimaryActionButton(
      c: c,
      // 游戏运行中即使暂时读不到实例，也必须能点「结束游戏」，否则会卡死。
      disabled: (inst == null || _preparing) && !_running,
      busy: _preparing && !_running,
      isStop: _running,
      onTap: () => _running ? _stopGame() : quickLaunch(),
    );
  }

  /// 下划线式页签：视觉更轻，7 个页签内容全部保留（index 与 _subBody 对应）。
  /// 版本管理已并入左侧版本栏，这里不再单独占一个页签。
  Widget _subTabs(McColors c) {
    const labels = ['设置', '模组', '日志', '崩溃', '联机'];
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
        ModsPanel(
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
        ),
        Column(
          children: [
            _multiSessionBar(c),
            Expanded(
              child: LaunchLogPanel(
                c: c,
                phase: _phase,
                lines: _logLines,
                running: _running,
                onStop: _stopGame,
                onOpenLog: () => LauncherTabState._openPath(
                  '${_store.minecraftDir}${Platform.pathSeparator}logs',
                ),
                onClear: () => setState(() => _logLines = []),
              ),
            ),
          ],
        ),
        CrashPanel(
          c: c,
          diag: _diag,
          onOpenReport: () =>
              LauncherTabState._openPath(_lastCrashReport ?? ''),
          onRerun: quickLaunch,
          onCopyDiagnostic: _copyDiagnostic,
          onOpenUrl: LauncherTabState._openUrl,
          onSearchMod: widget.onSearchMod,
          onAction: _handleCrashAction,
          onImportLog: _importCrashLog,
        ),
        MultiplayerPanel(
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
      ], _builtSubs),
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
      onJavaPicked: (_) => setState(() {}),
      onRepairComponents: () {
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
      },
      onDownloadJava: () async {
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
      },
    );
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
