/// split file
library;

import 'package:material_ui/material_ui.dart';

import 'core/mod_update_checker.dart';
import 'launcher/mod_manager.dart';
import 'ui/launcher_common.dart';
import 'ui/theme.dart';
import 'ui/widgets.dart';

class ModsPanel extends StatefulWidget {
  final McColors c;
  final List<ModEntry> mods;
  final bool loading;
  final String modsDir;
  final ValueChanged<ModEntry> onToggle;
  final ValueChanged<ModEntry> onTrash;
  final void Function(List<ModEntry> mods, bool enable)? onBatchToggle;
  final void Function(List<ModEntry> mods)? onBatchTrash;
  final VoidCallback onRefresh;
  final VoidCallback onOpenDir;
  /// 从本机选择 .jar 安装到当前实例的 mods 目录（宿主负责文件选择与复制）。
  final Future<void> Function()? onInstallFiles;

  /// 打开模组回收站（mods/.trash/，移除与更新旧版的存放处，可还原）。
  final Future<void> Function()? onOpenTrash;

  /// 在线更新检查：宿主执行检查后把结果按 mod 路径回填。
  final Map<String, ModUpdateInfo> updateInfos;
  final bool checkingUpdates;
  final Future<void> Function()? onCheckUpdates;
  /// 更新单个普通 mod（宿主负责下载覆盖 + 旧版移入回收站）。
  final Future<void> Function(ModEntry mod, ModUpdateInfo info)? onUpdateMod;
  /// 批量更新选中的普通 mod（汉化 mod 由宿主跳过）。
  final Future<void> Function(List<ModEntry> mods)? onBatchUpdate;

  const ModsPanel({
    super.key,
    required this.c,
    required this.mods,
    required this.loading,
    required this.modsDir,
    required this.onToggle,
    required this.onTrash,
    required this.onRefresh,
    required this.onOpenDir,
    this.onBatchToggle,
    this.onBatchTrash,
    this.onInstallFiles,
    this.onOpenTrash,
    this.updateInfos = const {},
    this.checkingUpdates = false,
    this.onCheckUpdates,
    this.onUpdateMod,
    this.onBatchUpdate,
  });

  @override
  State<ModsPanel> createState() => _ModsPanelState();
}

class _ModsPanelState extends State<ModsPanel> {
  final TextEditingController _query = TextEditingController();
  /// 0 = 全部，1 = 已启用，2 = 已禁用。
  int _group = 0;
  static const List<String> _groupLabels = ['全部', '已启用', '已禁用'];

  /// 是否处于多选模式。只有宿主提供批量回调时才允许开启。
  bool _multi = false;

  /// 选中的模组（按 path 标识；启用/禁用改名后 path 会变，但批量操作后退出多选）。
  final Set<String> _selected = <String>{};

  bool get _canMulti =>
      widget.onBatchToggle != null ||
      widget.onBatchTrash != null ||
      widget.onBatchUpdate != null;

  @override
  void dispose() {
    _query.dispose();
    super.dispose();
  }

  /// 按分组 + 关键词过滤后的 mod 列表（不影响批量操作的真实选中集）。
  List<ModEntry> get _visibleMods {
    final q = _query.text.trim().toLowerCase();
    return widget.mods.where((m) {
      if (_group == 1 && !m.enabled) return false;
      if (_group == 2 && m.enabled) return false;
      if (q.isEmpty) return true;
      return m.displayName.toLowerCase().contains(q) ||
          m.fileName.toLowerCase().contains(q) ||
          m.modId.toLowerCase().contains(q) ||
          m.modName.toLowerCase().contains(q);
    }).toList();
  }

  void _toggleMulti() {
    setState(() {
      _multi = !_multi;
      if (!_multi) _selected.clear();
    });
  }

  void _toggleSelected(ModEntry m) {
    setState(() {
      if (_selected.contains(m.path)) {
        _selected.remove(m.path);
      } else {
        _selected.add(m.path);
      }
    });
  }

  List<ModEntry> get _selectedMods =>
      widget.mods.where((m) => _selected.contains(m.path)).toList();

  void _batchEnable(bool enable) {
    final picked = _selectedMods;
    if (picked.isEmpty) return;
    widget.onBatchToggle?.call(picked, enable);
    setState(() {
      _multi = false;
      _selected.clear();
    });
  }

  void _batchTrash() {
    final picked = _selectedMods;
    if (picked.isEmpty) return;
    widget.onBatchTrash?.call(picked);
    setState(() {
      _multi = false;
      _selected.clear();
    });
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.c;
    final mods = widget.mods;
    final enabled = mods.where((m) => m.enabled).length;
    final zh = mods.where((m) => m.enabled && m.hasZhCn).length;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        McToolbar(
          children: [
            McPill('$enabled 启用', tone: McTone.ok),
            McPill('${mods.length - enabled} 禁用', tone: McTone.neutral),
            McPill('$zh 个含中文', tone: McTone.run),
            // McToolbar 内部 Wrap 已有 8px 间距，这里只留一个分组间隔。
            const SizedBox(width: 12),
            SizedBox(
              width: 210,
              height: 34,
              child: TextField(
                controller: _query,
                onChanged: (_) => setState(() {}),
                decoration: const InputDecoration(
                  isDense: true,
                  hintText: '搜索 Mod 名 / 文件名 / ModId',
                  prefixIcon: Icon(Icons.search, size: 16),
                  border: OutlineInputBorder(),
                ),
              ),
            ),
            for (var i = 0; i < _groupLabels.length; i++)
              FilterChip(
                label: Text(
                  _groupLabels[i],
                  style: const TextStyle(fontSize: 11),
                ),
                selected: _group == i,
                onSelected: (_) => setState(() => _group = i),
                visualDensity: VisualDensity.compact,
              ),
            if (widget.onCheckUpdates != null)
              smallBtn(
                context,
                label: widget.checkingUpdates ? '检查中…' : '检查更新',
                icon: widget.checkingUpdates
                    ? Icons.hourglass_top
                    : Icons.system_update_alt,
                onTap: widget.checkingUpdates ? null : widget.onCheckUpdates,
              ),
            smallBtn(
              context,
              label: '刷新',
              icon: Icons.refresh,
              onTap: widget.onRefresh,
            ),
            if (widget.onInstallFiles != null)
              smallBtn(
                context,
                label: '安装 Mod',
                icon: Icons.add_to_drive_outlined,
                onTap: widget.onInstallFiles!,
              ),
            smallBtn(
              context,
              label: '打开 mods',
              icon: Icons.folder_open,
              onTap: widget.onOpenDir,
            ),
            if (widget.onOpenTrash != null)
              smallBtn(
                context,
                label: '回收站',
                icon: Icons.delete_outline,
                onTap: widget.onOpenTrash!,
              ),
            if (_canMulti)
              smallBtn(
                context,
                label: _multi ? '退出多选' : '多选',
                icon: Icons.checklist,
                primary: _multi,
                onTap: _toggleMulti,
              ),
          ],
        ),
        Expanded(
          child: widget.loading
              ? const Center(child: CircularProgressIndicator(strokeWidth: 2))
              : mods.isEmpty
              ? McEmpty(
                  widget.modsDir.isEmpty
                      ? '该实例的模组目录还不存在\n'
                            '（版本隔离开启时，模组放在 versions\\<版本>\\mods）'
                      : 'mods 目录是空的\n把 .jar 拖进去，或用汉化工坊批量汉化后再来看',
                  icon: Icons.inventory_2_outlined,
                  child: widget.modsDir.isEmpty
                      ? null
                      : Text(
                          widget.modsDir,
                          style: McColors.mono.copyWith(
                            fontSize: 11,
                            color: c.muted,
                          ),
                        ),
                )
              : ListView.separated(
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  itemCount: _visibleMods.length,
                  separatorBuilder: (_, _) =>
                      Divider(height: 1, color: c.line2),
                  itemBuilder: (ctx, i) => _modRow(context, _visibleMods[i]),
                ),
        ),
        // 多选工具条：勾选后常驻底部，提供一键启用/禁用/移除。
        if (_multi)
          Container(
            decoration: BoxDecoration(
              color: c.card,
              border: Border(top: BorderSide(color: c.line)),
            ),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            child: Wrap(
              spacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(
                  '已选 ${_selected.length} / ${_visibleMods.length}',
                  style: TextStyle(fontSize: 12, color: c.text2),
                ),
                smallBtn(context, label: '全选', onTap: () {
                  setState(() => _selected.addAll(
                      _visibleMods.map((m) => m.path)));
                }),
                smallBtn(context, label: '取消全选', onTap: () {
                  setState(() => _selected.clear());
                }),
                if (widget.onBatchToggle != null)
                  smallBtn(
                    context,
                    label: '一键启用',
                    primary: true,
                    onTap: () => _batchEnable(true),
                  ),
                if (widget.onBatchToggle != null)
                  smallBtn(
                    context,
                    label: '一键禁用',
                    onTap: () => _batchEnable(false),
                  ),
                // 「一键更新」是新增入口：不用逐个勾选，直接把列表里所有
                // 有更新的（含已汉化需重译的）一起处理；下面原有的「批量更新」
                // 保持不变，仍只处理勾选项。两者语义不同，各留一个。
                if (widget.onBatchUpdate != null)
                  Builder(builder: (context) {
                    final updatable = widget.mods.where((m) {
                      final u = widget.updateInfos[m.path];
                      return u != null &&
                          u.latest != null &&
                          (u.canUpdate || u.needsRetranslate);
                    }).toList();
                    return Tooltip(
                      message: updatable.isEmpty
                          ? '列表里没有可用更新，先点「检查更新」'
                          : '更新全部 ${updatable.length} 个有更新的 mod'
                              '（含已汉化的会自动重译）',
                      child: smallBtn(
                        context,
                        label: updatable.isEmpty
                            ? '一键更新'
                            : '一键更新 ${updatable.length}',
                        icon: Icons.bolt,
                        primary: updatable.isNotEmpty,
                        onTap: updatable.isEmpty
                            ? null
                            : () {
                                widget.onBatchUpdate!.call(updatable);
                                setState(() {
                                  _multi = false;
                                  _selected.clear();
                                });
                              },
                      ),
                    );
                  }),
                if (widget.onBatchUpdate != null)
                  Builder(builder: (context) {
                    // 勾选的批量更新：选中项里有可更新的才亮，否则置灰并说清原因。
                    final updatable = _selectedMods.where((m) {
                      final u = widget.updateInfos[m.path];
                      return u != null &&
                          u.latest != null &&
                          (u.canUpdate || u.needsRetranslate);
                    }).length;
                    return Tooltip(
                      message: updatable > 0
                          ? '只更新勾选的 $updatable 个 mod'
                          : '勾选的 mod 没有可用更新，先点「检查更新」',
                      child: smallBtn(
                        context,
                        label: '批量更新',
                        icon: Icons.system_update_alt,
                        onTap: updatable == 0
                            ? null
                            : () {
                                final picked = _selectedMods;
                                widget.onBatchUpdate!.call(picked);
                                setState(() {
                                  _multi = false;
                                  _selected.clear();
                                });
                              },
                      ),
                    );
                  }),
                if (widget.onBatchTrash != null)
                  smallBtn(
                    context,
                    label: '一键移除',
                    danger: true,
                    onTap: _batchTrash,
                  ),
              ],
            ),
          ),
      ],
    );
  }

  Widget _modRow(BuildContext context, ModEntry m) {
    final selected = _selected.contains(m.path);
    final update = widget.updateInfos[m.path];
    // 已汉化的 mod 也允许更新，但按钮文案改为「更新并重译」：
    // 宿主会先把旧汉化版移入回收站，下载新版原版后重跑一遍翻译。
    final canRetranslate =
        update != null && update.needsRetranslate && update.latest != null;
    final canUpdatePlain = update != null && update.canUpdate;
    return InkWell(
      onTap: _multi ? () => _toggleSelected(m) : null,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
        child: Row(
          children: [
            if (_multi) ...[
              SizedBox(
                width: 22,
                height: 22,
                child: Checkbox(
                  value: selected,
                  onChanged: (_) => _toggleSelected(m),
                  materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
              ),
              const SizedBox(width: 6),
            ],
            Icon(
              m.enabled ? Icons.extension : Icons.extension_off,
              size: 16,
              color: m.enabled ? widget.c.grass : widget.c.muted,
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
                          m.displayName,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12.5,
                            color: m.enabled ? widget.c.text : widget.c.muted,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      if (m.loaderKind != '未知')
                        Flexible(
                          child: Text(
                            m.loaderKind,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                                fontSize: 10, color: widget.c.muted),
                          ),
                        ),
                      if (m.hasZhCn) ...[
                        const SizedBox(width: 6),
                        McPill('中文', tone: McTone.ok),
                      ],
                      if (update != null &&
                          update.status == ModUpdateStatus.hasUpdate) ...[
                        const SizedBox(width: 6),
                        McPill(
                          '可更新 ${update.latest?.version ?? ''}',
                          tone: McTone.warn,
                        ),
                      ],
                      if (update != null &&
                          update.status ==
                              ModUpdateStatus.localizedNeedRetranslate) ...[
                        const SizedBox(width: 6),
                        McPill('已汉化·需重译', tone: McTone.warn),
                      ],
                      // 检查过但远端没有同版本/同加载器的：明确告诉用户
                      // 「不是没更新，是不能装」，避免他去别处乱下跨版本包。
                      if (update != null &&
                          update.status == ModUpdateStatus.noCompatible) ...[
                        const SizedBox(width: 6),
                        McPill('无适配版本', tone: McTone.neutral),
                      ],
                    ],
                  ),
                  const SizedBox(height: 2),
                  Text(
                    '${m.fileName}'
                    '${m.modVersion.isNotEmpty ? '  ·  v${m.modVersion}' : ''}'
                    '  ·  ${(m.sizeBytes / 1024).toStringAsFixed(0)} KB',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 10.5, color: widget.c.muted),
                  ),
                ],
              ),
            ),
            if (!_multi) ...[
              const SizedBox(width: 8),
              // 更新按钮排在「禁用」之前：有新版是可以立刻处理的事，
              // 启用/禁用是日常开关，移除最危险放最后。
              // 没有新版就不渲染按钮，不给用户「点了没反应」的空位。
              if ((canUpdatePlain || canRetranslate) &&
                  widget.onUpdateMod != null) ...[
                smallBtn(
                  context,
                  label: canRetranslate ? '更新·重译' : '更新',
                  icon: Icons.system_update_alt,
                  primary: true,
                  onTap: () => widget.onUpdateMod!(m, update),
                ),
                const SizedBox(width: 6),
              ],
              smallBtn(
                context,
                label: m.enabled ? '禁用' : '启用',
                onTap: () => widget.onToggle(m),
              ),
              const SizedBox(width: 6),
              smallBtn(
                context,
                label: '移除',
                danger: true,
                onTap: () => widget.onTrash(m),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
