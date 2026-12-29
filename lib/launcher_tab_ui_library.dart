// ignore_for_file: invalid_use_of_protected_member
// part of 同一 library：可直接访问 LauncherTabState 的私有成员，
// 调用点写法不变；仅为按职责拆文件，无行为改动。
part of 'launcher_tab.dart';

extension _LauncherUiLibrary on LauncherTabState {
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
  void _showVersionMenu(
    GameScanEntry e,
    Offset pos, {
    VoidCallback? onDone,
    BuildContext? menuContext,
  }) {
    final c = McColors.of(context);
    final selected = _isEntrySelected(e);
    showMenu<String>(
      context: menuContext ?? context,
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
      onDone?.call();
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
}
