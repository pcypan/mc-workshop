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

  /// 0 = 全部，1 = 已启用，2 = 已禁用，3 = 可更新。
  int _group = 0;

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

  bool _hasUpdate(ModEntry m) {
    final u = widget.updateInfos[m.path];
    return u != null && u.latest != null && (u.canUpdate || u.needsRetranslate);
  }

  /// 按分组 + 关键词过滤后的 mod 列表（不影响批量操作的真实选中集）。
  List<ModEntry> get _visibleMods {
    final q = _query.text.trim().toLowerCase();
    return widget.mods.where((m) {
      if (_group == 1 && !m.enabled) return false;
      if (_group == 2 && m.enabled) return false;
      if (_group == 3 && !_hasUpdate(m)) return false;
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
    final updatable = mods.where(_hasUpdate).length;
    final groups = [
      ('全部 ${mods.length}', 0, mods.length),
      ('启用 $enabled', 1, enabled),
      ('禁用 ${mods.length - enabled}', 2, mods.length - enabled),
      ('可更新 $updatable', 3, updatable),
    ];
    // 顶部分组标签展示各分组总量，避免筛选后数字跟着变让人误以为数量漂移。
    final counts = <int, int>{
      0: mods.length,
      1: enabled,
      2: mods.length - enabled,
      3: updatable,
    };

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // 顶部工具行：搜索 / 分组筛选 / 右侧操作，对齐效果图 03。
        Padding(
          padding: const EdgeInsets.only(bottom: 10),
          child: Row(
            children: [
              SizedBox(
                width: 320,
                height: 36,
                child: TextField(
                  controller: _query,
                  onChanged: (_) => setState(() {}),
                  style: const TextStyle(fontSize: 12.5),
                  decoration: InputDecoration(
                    isDense: true,
                    filled: true,
                    fillColor: c.card,
                    hintText: '搜索文件名、Mod 名称或 ID',
                    hintStyle: TextStyle(fontSize: 12.5, color: c.muted),
                    prefixIcon: Icon(Icons.search, size: 17, color: c.muted),
                    suffixIcon: _query.text.isEmpty
                        ? null
                        : IconButton(
                            tooltip: '清空',
                            icon: const Icon(Icons.close, size: 15),
                            onPressed: () {
                              _query.clear();
                              setState(() {});
                            },
                          ),
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 8,
                    ),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(8),
                      borderSide: BorderSide(color: c.line),
                    ),
                    enabledBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(8),
                      borderSide: BorderSide(color: c.line),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Container(
                height: 36,
                padding: const EdgeInsets.all(3),
                decoration: BoxDecoration(
                  color: c.card2,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    for (final g in groups)
                      InkWell(
                        borderRadius: BorderRadius.circular(6),
                        onTap: () => setState(() => _group = g.$2),
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 13,
                            vertical: 6,
                          ),
                          decoration: BoxDecoration(
                            color: _group == g.$2 ? c.card : Colors.transparent,
                            borderRadius: BorderRadius.circular(6),
                            boxShadow: _group == g.$2
                                ? const [
                                    BoxShadow(
                                      color: Color(0x14000000),
                                      blurRadius: 4,
                                      offset: Offset(0, 1),
                                    ),
                                  ]
                                : null,
                          ),
                          child: Text(
                            g.$1,
                            style: TextStyle(
                              fontSize: 12,
                              color: _group == g.$2 ? c.grassDeep : c.text2,
                              fontWeight: _group == g.$2
                                  ? FontWeight.w700
                                  : FontWeight.w500,
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              const Spacer(),
              if (widget.onInstallFiles != null)
                _toolButton(
                  context,
                  label: '安装 Mod',
                  icon: Icons.add_box_outlined,
                  onTap: widget.onInstallFiles!,
                ),
              const SizedBox(width: 8),
              if (widget.onCheckUpdates != null)
                _toolButton(
                  context,
                  label: widget.checkingUpdates ? '检查中…' : '检查更新',
                  icon: widget.checkingUpdates
                      ? Icons.hourglass_top
                      : Icons.sync,
                  onTap: widget.checkingUpdates ? null : widget.onCheckUpdates,
                ),
              if (_canMulti) ...[
                const SizedBox(width: 8),
                InkWell(
                  borderRadius: BorderRadius.circular(7),
                  onTap: _toggleMulti,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 8,
                    ),
                    decoration: BoxDecoration(
                      color: _multi ? c.grassSoft : Colors.transparent,
                      borderRadius: BorderRadius.circular(7),
                    ),
                    child: Text(
                      '多选',
                      style: TextStyle(
                        fontSize: 12,
                        color: _multi ? c.grassDeep : c.text2,
                        fontWeight: _multi ? FontWeight.w700 : FontWeight.w500,
                      ),
                    ),
                  ),
                ),
              ],
            ],
          ),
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
              : Container(
                  decoration: BoxDecoration(
                    color: c.card,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: c.line2),
                  ),
                  clipBehavior: Clip.antiAlias,
                  child: Column(
                    children: [
                      _tableHeader(c, mods.length, counts),
                      Expanded(
                        child: _visibleMods.isEmpty
                            ? Center(
                                child: Text(
                                  '没有匹配的 Mod',
                                  style: TextStyle(
                                    fontSize: 12,
                                    color: c.muted,
                                  ),
                                ),
                              )
                            : ListView.separated(
                                padding: EdgeInsets.zero,
                                itemCount: _visibleMods.length,
                                separatorBuilder: (_, _) =>
                                    Divider(height: 1, color: c.line2),
                                itemBuilder: (ctx, i) =>
                                    _modRow(context, _visibleMods[i]),
                              ),
                      ),
                    ],
                  ),
                ),
        ),
        const SizedBox(height: 8),
        // 底部状态行：数量统计 + 低频入口（刷新 / 回收站 / 打开 mods）。
        Row(
          children: [
            Expanded(
              child: Text(
                '已显示 ${_visibleMods.length} / ${mods.length} 个 Mod · 更新不会改动 Mod 文件名',
                style: TextStyle(fontSize: 11, color: c.muted),
                overflow: TextOverflow.ellipsis,
              ),
            ),
            _footerLink('刷新', Icons.refresh, widget.onRefresh),
            if (widget.onOpenTrash != null) ...[
              const SizedBox(width: 14),
              _footerLink('回收站', Icons.delete_outline, widget.onOpenTrash!),
            ],
            const SizedBox(width: 14),
            _footerLink('打开 mods 文件夹', Icons.folder_open, widget.onOpenDir),
          ],
        ),
        // 多选工具条：勾选后常驻底部，提供一键启用/禁用/移除。
        if (_multi)
          Container(
            margin: const EdgeInsets.only(top: 8),
            decoration: BoxDecoration(
              color: c.card,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: c.line),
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
                smallBtn(
                  context,
                  label: '全选',
                  onTap: () {
                    setState(
                      () => _selected.addAll(_visibleMods.map((m) => m.path)),
                    );
                  },
                ),
                smallBtn(
                  context,
                  label: '取消全选',
                  onTap: () {
                    setState(() => _selected.clear());
                  },
                ),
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
                  Builder(
                    builder: (context) {
                      final updatableMods = widget.mods.where((m) {
                        final u = widget.updateInfos[m.path];
                        return u != null &&
                            u.latest != null &&
                            (u.canUpdate || u.needsRetranslate);
                      }).toList();
                      return Tooltip(
                        message: updatableMods.isEmpty
                            ? '列表里没有可用更新，先点「检查更新」'
                            : '更新全部 ${updatableMods.length} 个有更新的 mod'
                                  '（含已汉化的会自动重译）',
                        child: smallBtn(
                          context,
                          label: updatableMods.isEmpty
                              ? '一键更新'
                              : '一键更新 ${updatableMods.length}',
                          icon: Icons.bolt,
                          primary: updatableMods.isNotEmpty,
                          onTap: updatableMods.isEmpty
                              ? null
                              : () {
                                  widget.onBatchUpdate!.call(updatableMods);
                                  setState(() {
                                    _multi = false;
                                    _selected.clear();
                                  });
                                },
                        ),
                      );
                    },
                  ),
                if (widget.onBatchUpdate != null)
                  Builder(
                    builder: (context) {
                      // 勾选的批量更新：选中项里有可更新的才亮，否则置灰并说清原因。
                      final updatableCount = _selectedMods.where((m) {
                        final u = widget.updateInfos[m.path];
                        return u != null &&
                            u.latest != null &&
                            (u.canUpdate || u.needsRetranslate);
                      }).length;
                      return Tooltip(
                        message: updatableCount > 0
                            ? '只更新勾选的 $updatableCount 个 mod'
                            : '勾选的 mod 没有可用更新，先点「检查更新」',
                        child: smallBtn(
                          context,
                          label: '批量更新',
                          icon: Icons.system_update_alt,
                          onTap: updatableCount == 0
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
                    },
                  ),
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

  Widget _toolButton(
    BuildContext context, {
    required String label,
    required IconData icon,
    VoidCallback? onTap,
  }) {
    final c = widget.c;
    final enabled = onTap != null;
    return Material(
      color: enabled ? c.card : c.card2,
      borderRadius: BorderRadius.circular(7),
      child: InkWell(
        borderRadius: BorderRadius.circular(7),
        onTap: onTap,
        child: Container(
          height: 36,
          padding: const EdgeInsets.symmetric(horizontal: 12),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(7),
            border: Border.all(color: c.line2),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 15, color: enabled ? c.grass : c.muted),
              const SizedBox(width: 6),
              Text(
                label,
                style: TextStyle(
                  fontSize: 12,
                  color: enabled ? c.grassDeep : c.muted,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _footerLink(String label, IconData icon, VoidCallback onTap) {
    final c = widget.c;
    return InkWell(
      borderRadius: BorderRadius.circular(4),
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 2),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 13, color: c.muted),
            const SizedBox(width: 4),
            Text(label, style: TextStyle(fontSize: 11, color: c.text2)),
          ],
        ),
      ),
    );
  }

  Widget _tableHeader(McColors c, int total, Map<int, int> counts) {
    return Container(
      height: 38,
      decoration: BoxDecoration(
        color: c.card,
        border: Border(bottom: BorderSide(color: c.line2)),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: Row(
        children: [
          if (_multi) const SizedBox(width: 32),
          Expanded(
            child: Text(
              'Mod',
              style: TextStyle(
                fontSize: 11.5,
                color: c.muted,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          _colTitle(c, '版本', 118),
          _colTitle(c, '状态', 104),
          _colTitle(c, '更新状态', 116),
          _colTitle(c, '操作', _multi ? 0 : 164, align: TextAlign.right),
        ],
      ),
    );
  }

  Widget _colTitle(
    McColors c,
    String label,
    double width, {
    TextAlign align = TextAlign.left,
  }) {
    return SizedBox(
      width: width,
      child: Text(
        label,
        textAlign: align,
        style: TextStyle(
          fontSize: 11.5,
          color: c.muted,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }

  Widget _modIcon(BuildContext context, ModEntry m) {
    final c = McColors.of(context);
    final bytes = m.iconBytes;
    if (bytes != null && bytes.isNotEmpty) {
      return Container(
        width: 34,
        height: 34,
        clipBehavior: Clip.antiAlias,
        decoration: BoxDecoration(
          color: c.card,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: c.line2),
        ),
        child: Image.memory(
          bytes,
          key: ValueKey('mod_icon_${m.fileName}'),
          width: 34,
          height: 34,
          fit: BoxFit.cover,
          gaplessPlayback: true,
          filterQuality: FilterQuality.medium,
          errorBuilder: (_, _, _) => _fallbackModIcon(m),
        ),
      );
    }
    return _fallbackModIcon(m);
  }

  Widget _fallbackModIcon(ModEntry m) {
    // jar 里没带图标素材时，用稳定色块 + 首字母替代，避免列表变成纯文字。
    const palette = [
      Color(0xFF3B82F6),
      Color(0xFF22A06B),
      Color(0xFFF59E0B),
      Color(0xFF8B5CF6),
      Color(0xFFEC4899),
      Color(0xFF06B6D4),
      Color(0xFFEF6C4D),
      Color(0xFF64748B),
    ];
    final seed = (m.modId.isNotEmpty ? m.modId : m.fileName).codeUnits
        .fold<int>(0, (a, b) => (a * 31 + b) & 0x7fffffff);
    final color = palette[seed % palette.length];
    final name = m.displayName.trim();
    final initial = name.isEmpty ? 'M' : name.characters.first.toUpperCase();
    return Container(
      width: 34,
      height: 34,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.16),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: color.withValues(alpha: 0.28)),
      ),
      child: Text(
        initial,
        style: TextStyle(
          fontSize: 15,
          fontWeight: FontWeight.w800,
          color: color,
        ),
      ),
    );
  }

  Widget _modRow(BuildContext context, ModEntry m) {
    final c = widget.c;
    final selected = _selected.contains(m.path);
    final update = widget.updateInfos[m.path];
    // 已汉化的 mod 也允许更新，但按钮文案改为「更新并重译」：
    // 宿主会先把旧汉化版移入回收站，下载新版原版后重跑一遍翻译。
    final canRetranslate =
        update != null && update.needsRetranslate && update.latest != null;
    final canUpdatePlain = update != null && update.canUpdate;
    final updateReady = canUpdatePlain || canRetranslate;
    return InkWell(
      onTap: _multi ? () => _toggleSelected(m) : null,
      child: Container(
        height: 58,
        color: selected
            ? c.grassSoft.withValues(alpha: 0.45)
            : Colors.transparent,
        padding: const EdgeInsets.symmetric(horizontal: 16),
        child: Row(
          children: [
            if (_multi) ...[
              SizedBox(
                width: 32,
                child: Checkbox(
                  value: selected,
                  onChanged: (_) => _toggleSelected(m),
                  materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
              ),
            ],
            _modIcon(context, m),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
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
                            fontSize: 13,
                            fontWeight: FontWeight.w700,
                            color: m.enabled ? c.text : c.muted,
                          ),
                        ),
                      ),
                      if (m.hasZhCn) ...[
                        const SizedBox(width: 6),
                        McPill('中文', tone: McTone.ok),
                      ],
                      if (m.loaderKind != '未知') ...[
                        const SizedBox(width: 6),
                        Flexible(
                          child: Text(
                            m.loaderKind,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(fontSize: 10, color: c.muted),
                          ),
                        ),
                      ],
                      if (update != null &&
                          update.status == ModUpdateStatus.noCompatible) ...[
                        const SizedBox(width: 6),
                        McPill('无适配版本', tone: McTone.neutral),
                      ],
                      if (update != null &&
                          update.status ==
                              ModUpdateStatus.localizedNeedRetranslate) ...[
                        const SizedBox(width: 6),
                        McPill('已汉化·需重译', tone: McTone.warn),
                      ],
                    ],
                  ),
                  const SizedBox(height: 3),
                  Text(
                    m.fileName,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 10.5, color: c.muted),
                  ),
                ],
              ),
            ),
            // 版本列
            SizedBox(
              width: 118,
              child: Text(
                m.modVersion.trim().isEmpty ? '—' : 'v${m.modVersion.trim()}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 11.5,
                  color: c.text2,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ),
            // 状态列
            SizedBox(
              width: 104,
              child: Row(
                children: [
                  Container(
                    width: 6,
                    height: 6,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: m.enabled ? const Color(0xFF2E9B63) : c.muted,
                    ),
                  ),
                  const SizedBox(width: 7),
                  Text(
                    m.enabled ? '启用中' : '已禁用',
                    style: TextStyle(
                      fontSize: 11.5,
                      color: m.enabled ? c.text : c.muted,
                      fontWeight: m.enabled ? FontWeight.w500 : FontWeight.w400,
                    ),
                  ),
                ],
              ),
            ),
            // 更新列：有更新时给可点的更新按钮（多选时隐藏，避免和底部工具条重复）。
            SizedBox(
              width: 116,
              child: _multi
                  ? (updateReady
                        ? McPill('可更新', tone: McTone.warn)
                        : Text(
                            '—',
                            style: TextStyle(fontSize: 11.5, color: c.muted),
                          ))
                  : updateReady && widget.onUpdateMod != null
                  ? Align(
                      alignment: Alignment.centerLeft,
                      child: _updateButton(
                        context,
                        label: canRetranslate ? '更新·重译' : '更新',
                        onTap: () => widget.onUpdateMod!(m, update),
                      ),
                    )
                  : Text(
                      update != null &&
                              update.status == ModUpdateStatus.hasUpdate
                          ? '有更新'
                          : '—',
                      style: TextStyle(fontSize: 11.5, color: c.muted),
                    ),
            ),
            // 操作列
            SizedBox(
              width: _multi ? 0 : 164,
              child: _multi
                  ? const SizedBox.shrink()
                  : Row(
                      mainAxisAlignment: MainAxisAlignment.end,
                      children: [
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
                    ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _updateButton(
    BuildContext context, {
    required String label,
    required VoidCallback onTap,
  }) {
    return InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
        decoration: BoxDecoration(
          color: const Color(0xFFFFF1D6),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: const Color(0xFFF5D08A)),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(
              Icons.download_rounded,
              size: 13,
              color: Color(0xFFB54708),
            ),
            const SizedBox(width: 4),
            Text(
              label,
              style: const TextStyle(
                fontSize: 11,
                color: Color(0xFFB54708),
                fontWeight: FontWeight.w700,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
