/// 游戏中心「版本管理」子页：扫描本机游戏，按版本一行展示，参考 PCL2 分组折叠。
///
/// 只做展示与回调，不持有全局状态：扫描结果、选择态、收藏态都存在
/// LauncherStore（见 game_scanner.dart / launcher_store.dart）。
/// 两个移除动作的语义严格区分：
/// - 「移除」只把条目从游戏库里去掉，**不删除磁盘上的任何文件**（安全，可重扫找回）；
/// - 「删除」红字，二次确认后真删该版本目录（优先回收站），不可撤销。
library;

import 'dart:io';

import 'package:flutter/material.dart';

import 'launcher/game_scanner.dart';
import 'ui/theme.dart';
import 'ui/widgets.dart';

/// 一个展示分组：标题 + 属于它的条目。
class _Group {
  final String title;
  final List<GameScanEntry> entries;
  final bool collapsedByDefault;
  final IconData icon;

  const _Group(this.title, this.entries, this.collapsedByDefault, this.icon);
}

class GameLibraryPanel extends StatefulWidget {
  final McColors c;
  final List<GameScanEntry> entries;
  final String selectedKey;

  /// 扫描中显示进度，按钮禁用，避免重复触发整盘扫描。
  final bool scanning;
  final String scanMessage;
  final String currentRoot;

  final VoidCallback onScanFolder;
  final VoidCallback onScanDrive;
  final VoidCallback onClearAll;
  final void Function(GameScanEntry entry) onSelect;
  final void Function(GameScanEntry entry) onRemove;
  final void Function(GameScanEntry entry) onToggleStar;
  final void Function(GameScanEntry entry) onOpenFolder;
  final void Function(GameScanEntry entry) onDelete;

  const GameLibraryPanel({
    super.key,
    required this.c,
    required this.entries,
    required this.selectedKey,
    required this.scanning,
    required this.scanMessage,
    required this.currentRoot,
    required this.onScanFolder,
    required this.onScanDrive,
    required this.onClearAll,
    required this.onSelect,
    required this.onRemove,
    required this.onToggleStar,
    required this.onOpenFolder,
    required this.onDelete,
  });

  @override
  State<GameLibraryPanel> createState() => _GameLibraryPanelState();
}

class _GameLibraryPanelState extends State<GameLibraryPanel> {
  /// 用户手动展开/折叠过的分组标题；不在集合里的用分组默认值。
  final Map<String, bool> _collapsedOverride = {};

  List<_Group> _buildGroups() {
    final star = <GameScanEntry>[];
    final forge = <GameScanEntry>[];
    final fabric = <GameScanEntry>[];
    final neo = <GameScanEntry>[];
    final otherLoader = <GameScanEntry>[];
    final vanilla = <GameScanEntry>[];
    final broken = <GameScanEntry>[];

    // 与侧栏同一口径：包里已经有加载器版时，原版底包不再单独占一行。
    // 原版底包没有加载器，点它进不去整合包，列出来只会被误点。
    for (final e in preferLoaderVersions(widget.entries)) {
      if (e.isStar) {
        star.add(e);
        continue;
      }
      if (!e.launchable) {
        broken.add(e);
        continue;
      }
      final l = e.loader.toLowerCase();
      if (l.contains('forge') && !l.contains('neo')) {
        forge.add(e);
      } else if (l.contains('neo')) {
        neo.add(e);
      } else if (l.contains('fabric')) {
        fabric.add(e);
      } else if (l.isEmpty || l == 'vanilla' || l == '原版') {
        vanilla.add(e);
      } else {
        otherLoader.add(e);
      }
    }

    final groups = <_Group>[
      if (star.isNotEmpty) _Group('收藏夹', star, false, Icons.star_rounded),
      if (forge.isNotEmpty) _Group('Forge 版本', forge, false, Icons.auto_awesome_outlined),
      if (neo.isNotEmpty) _Group('NeoForge 版本', neo, false, Icons.auto_awesome_outlined),
      if (fabric.isNotEmpty) _Group('Fabric 版本', fabric, false, Icons.grid_view_outlined),
      if (otherLoader.isNotEmpty) _Group('其它加载器', otherLoader, false, Icons.extension_outlined),
      if (vanilla.isNotEmpty) _Group('原版', vanilla, false, Icons.videogame_asset_outlined),
      if (broken.isNotEmpty) _Group('待补全版本', broken, true, Icons.build_outlined),
    ];
    return groups;
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.c;
    final groups = _buildGroups();
    return McPanel(
      title: '版本管理',
      note: '${widget.currentRoot} · ${widget.entries.length} 个游戏',
      icon: Icons.sports_esports_outlined,
      fill: true,
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _toolbar(context),
          if (widget.scanning) ...[
            const SizedBox(height: 10),
            Row(
              children: [
                SizedBox(
                  width: 14,
                  height: 14,
                  child: CircularProgressIndicator(strokeWidth: 2, color: c.grass),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    widget.scanMessage.isEmpty ? '正在扫描游戏…' : widget.scanMessage,
                    style: TextStyle(fontSize: 11.5, color: c.muted),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ],
            ),
          ],
          const SizedBox(height: 8),
          Expanded(
            child: widget.entries.isEmpty
                ? McEmpty(
                    '还没有扫描到游戏\n点「扫描文件夹」选一个目录，或「扫描整盘」自动查找',
                    icon: Icons.search_off_outlined,
                    child: _emptyActions(context),
                  )
                : ListView.separated(
                    key: const Key('game_library_list'),
                    itemCount: groups.length,
                    separatorBuilder: (_, _) => const SizedBox(height: 6),
                    itemBuilder: (context, i) => _groupCard(context, groups[i]),
                  ),
          ),
        ],
      ),
    );
  }

  Widget _toolbar(BuildContext context) {
    return McToolbar(
      children: [
        _btn(
          context,
          label: '扫描文件夹',
          icon: Icons.folder_open_outlined,
          primary: true,
          onTap: widget.scanning ? null : widget.onScanFolder,
        ),
        _btn(
          context,
          label: '扫描整盘',
          icon: Icons.storage_outlined,
          onTap: widget.scanning ? null : widget.onScanDrive,
        ),
        _btn(
          context,
          label: '清空列表',
          icon: Icons.delete_sweep_outlined,
          onTap: widget.scanning || widget.entries.isEmpty ? null : widget.onClearAll,
        ),
        const SizedBox(width: 4),
        Text(
          '移除只从列表删除 · 删除会真删磁盘（有警告）',
          style: TextStyle(fontSize: 10.5, color: widget.c.muted),
        ),
      ],
    );
  }

  Widget _emptyActions(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        _btn(
          context,
          label: '扫描文件夹',
          icon: Icons.folder_open_outlined,
          primary: true,
          onTap: widget.scanning ? null : widget.onScanFolder,
        ),
        const SizedBox(width: 8),
        _btn(
          context,
          label: '扫描整盘',
          icon: Icons.storage_outlined,
          onTap: widget.scanning ? null : widget.onScanDrive,
        ),
      ],
    );
  }

  Widget _groupCard(BuildContext context, _Group group) {
    final c = widget.c;
    final collapsed = _collapsedOverride[group.title] ?? group.collapsedByDefault;
    // ExpansionTile 内部是 ListTile，必须包在透明 Material 里，
    // 否则水波纹会被 McPanel 的背景盖住（Flutter debug 断言）。
    return Material(
      color: Colors.transparent,
      child: ExpansionTile(
        key: Key('group_${group.title}'),
        initiallyExpanded: !collapsed,
        onExpansionChanged: (expanded) =>
            setState(() => _collapsedOverride[group.title] = !expanded),
        leading: Icon(group.icon, size: 16, color: c.muted),
        title: Text(
          '${group.title} (${group.entries.length})',
          style: TextStyle(fontSize: 12, fontWeight: FontWeight.w500, color: c.text),
        ),
        tilePadding: const EdgeInsets.symmetric(horizontal: 8),
        childrenPadding: const EdgeInsets.only(left: 4, right: 4, bottom: 4),
        children: [
          for (final e in group.entries) _entryRow(context, e),
        ],
      ),
    );
  }

  Widget _entryRow(BuildContext context, GameScanEntry e) {
    final c = widget.c;
    final on = e.key == widget.selectedKey;
    return Container(
      key: ValueKey(e.key),
      margin: const EdgeInsets.only(bottom: 6),
      padding: const EdgeInsets.fromLTRB(10, 8, 8, 8),
      decoration: BoxDecoration(
        color: on ? c.grassSoft : c.card2,
        border: Border.all(color: on ? c.grassDeep : c.line2),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          // 收藏星标：置顶到「收藏夹」分组。
          InkWell(
            onTap: () => widget.onToggleStar(e),
            borderRadius: BorderRadius.circular(4),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 4),
              child: Icon(
                e.isStar ? Icons.star_rounded : Icons.star_border_rounded,
                size: 17,
                color: e.isStar ? c.gold : c.muted,
              ),
            ),
          ),
          const SizedBox(width: 3),
          Icon(
            on ? Icons.check_circle : Icons.videogame_asset_outlined,
            size: 18,
            color: on ? c.grass : c.muted,
          ),
          const SizedBox(width: 9),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Flexible(
                      child: Text(
                        e.title,
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: on ? FontWeight.w600 : FontWeight.normal,
                          color: c.text,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    if (on) ...[
                      const SizedBox(width: 6),
                      const McPill('当前', tone: McTone.ok),
                    ],
                    if (!e.launchable) ...[
                      const SizedBox(width: 6),
                      const McPill('待补全', tone: McTone.warn),
                    ],
                  ],
                ),
                const SizedBox(height: 3),
                Tooltip(
                  message: e.root,
                  child: Text(
                    // 包内多个版本各占一行（PCL 实例边界），副标题直接用包名
                    // 标归属；标准根没有包名，退回缩略路径。
                    '${e.packLabel.isNotEmpty ? e.packLabel : _shortPath(e.root)}'
                    ' · ${e.modsCount} 个模组',
                    style: TextStyle(fontSize: 10.5, color: c.muted),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          _btn(
            context,
            label: on ? '已选择' : '选择',
            icon: on ? Icons.check : Icons.play_arrow_rounded,
            primary: !on,
            onTap: on ? null : () => widget.onSelect(e),
          ),
          const SizedBox(width: 6),
          _iconBtn(
            context,
            tooltip: '打开版本文件夹',
            icon: Icons.folder_open_outlined,
            onTap: () => widget.onOpenFolder(e),
          ),
          const SizedBox(width: 6),
          _btn(
            context,
            label: '移除',
            icon: Icons.close_outlined,
            onTap: () => widget.onRemove(e),
          ),
          const SizedBox(width: 6),
          _btn(
            context,
            label: '删除',
            icon: Icons.delete_forever_outlined,
            danger: true,
            onTap: () => widget.onDelete(e),
          ),
        ],
      ),
    );
  }

  Widget _iconBtn(
    BuildContext context, {
    required String tooltip,
    required IconData icon,
    VoidCallback? onTap,
  }) {
    final c = widget.c;
    return Tooltip(
      message: tooltip,
      child: InkWell(
        borderRadius: BorderRadius.circular(5),
        onTap: onTap,
        child: Container(
          width: 28,
          height: 28,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            border: Border.all(color: c.line2),
            borderRadius: BorderRadius.circular(5),
          ),
          child: Icon(icon, size: 14, color: c.text2),
        ),
      ),
    );
  }

  Widget _btn(
    BuildContext context, {
    required String label,
    IconData? icon,
    VoidCallback? onTap,
    bool primary = false,
    bool danger = false,
  }) {
    final c = widget.c;
    final color = danger ? c.red : (primary ? c.grass : c.text2);
    return InkWell(
      borderRadius: BorderRadius.circular(5),
      onTap: onTap,
      child: Container(
        height: 28,
        padding: const EdgeInsets.symmetric(horizontal: 9),
        decoration: BoxDecoration(
          color: onTap == null
              ? c.line2.withValues(alpha: 0.3)
              : Colors.transparent,
          border: Border.all(
            color: onTap == null ? c.line2 : color.withValues(alpha: 0.5),
          ),
          borderRadius: BorderRadius.circular(5),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (icon != null) ...[
              Icon(icon, size: 13, color: onTap == null ? c.muted : color),
              const SizedBox(width: 4),
            ],
            Text(
              label,
              style: TextStyle(
                fontSize: 11,
                color: onTap == null ? c.muted : color,
                fontWeight: danger ? FontWeight.w600 : FontWeight.normal,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 路径只显示末尾几段，完整路径走 Tooltip。
String _shortPath(String p, {int keep = 3}) {
  final parts = p.split(RegExp(r'[\\/]'));
  if (parts.length <= keep) return p;
  return '…${Platform.pathSeparator}${parts.sublist(parts.length - keep).join(Platform.pathSeparator)}';
}
