/// 驾驶舱方案（方案 B）左侧栏：212px 展开 / 56px 折叠，按分组组织全部功能入口。
///
/// 展开态带一个跨组搜索框：入口涨到 23 个、分 4 组之后，找「光影包汉化」
/// 这类低频功能要先想它在哪组，搜索比记分组快。
library;

import 'package:material_ui/material_ui.dart';

import 'theme.dart';

/// 侧栏中的一个跳转入口。
class CockpitNavItem {
  const CockpitNavItem({
    required this.label,
    required this.tab,
    required this.icon,
    this.activeTabs,
    this.badge,
    this.keywords = const [],
  });

  final String label;
  final int tab;
  final IconData icon;

  /// 同类页面（如 Mod/资源包/光影下载）共用同一个入口的高亮集合。
  final Set<int>? activeTabs;
  final int? badge;

  /// 搜索用的额外关键词（英文名、简称、旧叫法）。
  /// 例：`光影包汉化` 加 `shader`，`Mod 体检` 加 `mod check`。
  final List<String> keywords;

  bool isActive(int current) =>
      activeTabs != null ? activeTabs!.contains(current) : current == tab;

  /// 是否命中搜索词（label 与 keywords 均为不区分大小写的包含匹配）。
  bool matches(String q) {
    final low = q.toLowerCase();
    if (label.toLowerCase().contains(low)) return true;
    for (final k in keywords) {
      if (k.toLowerCase().contains(low)) return true;
    }
    return false;
  }
}

/// 侧栏中的一个分组。
class CockpitNavGroup {
  const CockpitNavGroup({
    required this.label,
    required this.icon,
    required this.items,
  });

  final String label;
  final IconData icon;
  final List<CockpitNavItem> items;

  bool contains(int current) => items.any((i) => i.isActive(current));
}

/// 一条搜索结果：入口 + 它所属分组（结果里要显示分组名做定位）。
typedef CockpitNavHit = ({CockpitNavItem item, CockpitNavGroup group});

/// 驾驶舱侧栏。分组展开状态由外部持有，切页/折叠不丢失。
class CockpitSidebar extends StatefulWidget {
  const CockpitSidebar({
    super.key,
    required this.groups,
    required this.currentTab,
    required this.collapsed,
    required this.onToggleCollapse,
    required this.onNavigate,
    required this.expandedGroups,
    required this.onToggleGroup,
    required this.footerLine,
    required this.isDark,
    required this.onToggleTheme,
  });

  final List<CockpitNavGroup> groups;
  final int currentTab;
  final bool collapsed;
  final VoidCallback onToggleCollapse;
  final void Function(int tab) onNavigate;
  final Set<int> expandedGroups;
  final void Function(int group) onToggleGroup;
  final String footerLine;
  final bool isDark;
  final VoidCallback onToggleTheme;

  @override
  State<CockpitSidebar> createState() => _CockpitSidebarState();
}

class _CockpitSidebarState extends State<CockpitSidebar> {
  final TextEditingController _search = TextEditingController();
  String _q = '';

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  bool get _searching => _q.trim().isNotEmpty;

  /// 跨组命中：按分组顺序、组内顺序平铺。
  List<CockpitNavHit> get _hits {
    final q = _q.trim();
    if (q.isEmpty) return const [];
    return [
      for (final g in widget.groups)
        for (final it in g.items)
          if (it.matches(q)) (item: it, group: g),
    ];
  }

  void _clearSearch() {
    _search.clear();
    setState(() => _q = '');
  }

  void _go(int tab) {
    _clearSearch();
    widget.onNavigate(tab);
  }

  @override
  Widget build(BuildContext context) {
    final c = McColors.of(context);
    // 固定宽度切换（212↔56）。曾用 AnimatedContainer 做宽度补间，
    // 动画中间态会把导航行压到十几像素并触发 RenderFlex 溢出；
    // 桌面端瞬时切换更干净，也不影响任何交互。
    return Container(
      width: widget.collapsed ? 56 : 212,
      decoration: BoxDecoration(
        color: c.rail,
        border: Border(right: BorderSide(color: c.line)),
      ),
      child: widget.collapsed ? _rail(c) : _expanded(c),
    );
  }

  Widget _expanded(McColors c) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          height: 46,
          padding: const EdgeInsets.symmetric(horizontal: 10),
          decoration: BoxDecoration(
            border: Border(bottom: BorderSide(color: c.line2)),
          ),
          child: Row(
            children: [
              Tooltip(
                message: '收起侧栏',
                child: InkWell(
                  key: const Key('cockpit_sidebar_toggle'),
                  borderRadius: BorderRadius.circular(7),
                  onTap: widget.onToggleCollapse,
                  child: Padding(
                    padding: const EdgeInsets.all(7),
                    child: Icon(Icons.menu, size: 18, color: c.text2),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'MC 汉化启动器',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                      fontSize: 13, fontWeight: FontWeight.w600, color: c.text),
                ),
              ),
            ],
          ),
        ),
        _searchBox(c),
        Expanded(
          // 用 SingleChildScrollView 而非 ListView：入口总数仅 23 项，
          // 全部构建可保证底部「系统」组始终在树里（测试与键盘导航都依赖这点）。
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(9, 8, 9, 10),
            child: _searching
                ? _searchResults(c)
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      for (var i = 0; i < widget.groups.length; i++)
                        _group(c, i, widget.groups[i]),
                    ],
                  ),
          ),
        ),
        Container(
          padding: const EdgeInsets.fromLTRB(14, 10, 10, 10),
          decoration: BoxDecoration(
            border: Border(top: BorderSide(color: c.line2)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(widget.footerLine,
                  maxLines: 2,
                  style: TextStyle(fontSize: 10.5, color: c.muted, height: 1.5)),
              const SizedBox(height: 6),
              _themeButton(c),
            ],
          ),
        ),
      ],
    );
  }

  Widget _searchBox(McColors c) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(9, 8, 9, 0),
      child: SizedBox(
        height: 30,
        child: TextField(
          key: const Key('cockpit_search'),
          controller: _search,
          style: TextStyle(fontSize: 12, color: c.text),
          cursorHeight: 14,
          textInputAction: TextInputAction.go,
          onChanged: (v) => setState(() => _q = v),
          // 回车直达第一条：只记得名字、懒得再点一下时很顺手。
          onSubmitted: (_) {
            final hits = _hits;
            if (hits.isNotEmpty) _go(hits.first.item.tab);
          },
          decoration: InputDecoration(
            isDense: true,
            hintText: '搜索功能…',
            hintStyle: TextStyle(fontSize: 11.5, color: c.muted),
            prefixIcon: Icon(Icons.search, size: 14, color: c.muted),
            prefixIconConstraints:
                const BoxConstraints(minWidth: 26, minHeight: 26),
            suffixIcon: _q.isEmpty
                ? null
                : InkWell(
                    key: const Key('cockpit_search_clear'),
                    onTap: _clearSearch,
                    child: Icon(Icons.close, size: 13, color: c.muted),
                  ),
            suffixIconConstraints:
                const BoxConstraints(minWidth: 24, minHeight: 24),
            filled: true,
            fillColor: c.card,
            contentPadding:
                const EdgeInsets.symmetric(horizontal: 6, vertical: 7),
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(7),
              borderSide: BorderSide(color: c.line2),
            ),
            enabledBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(7),
              borderSide: BorderSide(color: c.line2),
            ),
            focusedBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(7),
              borderSide: BorderSide(color: c.grass),
            ),
          ),
        ),
      ),
    );
  }

  Widget _searchResults(McColors c) {
    final hits = _hits;
    if (hits.isEmpty) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(9, 10, 9, 0),
        child: Text('没有匹配的功能',
            style: TextStyle(fontSize: 11.5, color: c.muted)),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.only(left: 9, bottom: 6),
          child: Text('${hits.length} 个结果 · 回车直达第一项',
              style: TextStyle(fontSize: 10, color: c.muted)),
        ),
        for (final h in hits) _hitRow(c, h),
      ],
    );
  }

  Widget _hitRow(McColors c, CockpitNavHit h) {
    final on = h.item.isActive(widget.currentTab);
    return InkWell(
      key: Key('cockpit_nav_${h.item.tab}'),
      borderRadius: BorderRadius.circular(7),
      hoverColor: c.grassSoft.withValues(alpha: 0.45),
      onTap: () => _go(h.item.tab),
      child: Container(
        height: 36,
        padding: const EdgeInsets.only(left: 9, right: 8),
        margin: const EdgeInsets.only(bottom: 2),
        decoration: BoxDecoration(
          color: on ? c.grassSoft : Colors.transparent,
          borderRadius: BorderRadius.circular(7),
        ),
        child: Row(
          children: [
            Icon(h.item.icon,
                size: 15,
                color: on ? c.grass : c.text2.withValues(alpha: 0.72)),
            const SizedBox(width: 9),
            Expanded(
              child: Text(h.item.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                      fontSize: 12.5,
                      color: on ? c.text : c.text2,
                      fontWeight:
                          on ? FontWeight.w600 : FontWeight.normal)),
            ),
            const SizedBox(width: 6),
            Text(h.group.label,
                style: TextStyle(fontSize: 9.5, color: c.muted)),
          ],
        ),
      ),
    );
  }

  Widget _group(McColors c, int index, CockpitNavGroup g) {
    final expanded = widget.expandedGroups.contains(index);
    final active = g.contains(widget.currentTab);
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Tooltip(
            message: g.label,
            child: InkWell(
              key: Key('cockpit_group_${g.label}'),
              borderRadius: BorderRadius.circular(7),
              onTap: () => widget.onToggleGroup(index),
              child: Container(
                height: 32,
                padding: const EdgeInsets.symmetric(horizontal: 9),
                decoration: BoxDecoration(
                  color: active ? c.grassSoft : Colors.transparent,
                  borderRadius: BorderRadius.circular(7),
                ),
                child: Row(
                  children: [
                    Icon(g.icon,
                        size: 16,
                        color: active ? c.grass : c.text2.withValues(alpha: 0.75)),
                    const SizedBox(width: 9),
                    Expanded(
                      child: Text(g.label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                              fontSize: 10.5,
                              letterSpacing: 0.6,
                              color: active ? c.grass : c.muted)),
                    ),
                    Icon(
                      expanded
                          ? Icons.expand_less
                          : Icons.keyboard_arrow_down_outlined,
                      size: 14,
                      color: c.muted,
                    ),
                  ],
                ),
              ),
            ),
          ),
          if (expanded) ...[
            const SizedBox(height: 2),
            for (final item in g.items) _navItem(c, item),
          ],
        ],
      ),
    );
  }

  Widget _navItem(McColors c, CockpitNavItem item) {
    final on = item.isActive(widget.currentTab);
    return InkWell(
      key: Key('cockpit_nav_${item.tab}'),
      borderRadius: BorderRadius.circular(7),
      hoverColor: c.grassSoft.withValues(alpha: 0.45),
      onTap: () => widget.onNavigate(item.tab),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 160),
        height: 38,
        padding: const EdgeInsets.only(left: 9, right: 8),
        decoration: BoxDecoration(
          color: on ? c.grassSoft : Colors.transparent,
          borderRadius: BorderRadius.circular(7),
        ),
        child: Stack(
          children: [
            if (on)
              Positioned(
                left: 0,
                top: 6,
                bottom: 6,
                child: Container(
                    width: 2.5,
                    decoration: BoxDecoration(
                        color: c.grass,
                        borderRadius: BorderRadius.circular(2))),
              ),
            Row(
              children: [
                Icon(item.icon,
                    size: 16,
                    color: on ? c.grass : c.text2.withValues(alpha: 0.72)),
                const SizedBox(width: 9),
                Expanded(
                  child: Text(item.label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                          fontSize: 12.5,
                          color: on ? c.text : c.text2,
                          fontWeight: on ? FontWeight.w600 : FontWeight.normal)),
                ),
                if (item.badge != null && item.badge! > 0)
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                    decoration: BoxDecoration(
                      color: c.card2,
                      borderRadius: BorderRadius.circular(9),
                    ),
                    child: Text('${item.badge}',
                        style: TextStyle(fontSize: 10, color: c.muted)),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _rail(McColors c) {
    return Column(
      children: [
        Container(
          height: 46,
          decoration: BoxDecoration(
            border: Border(bottom: BorderSide(color: c.line2)),
          ),
          child: Center(
            child: Tooltip(
              message: '展开侧栏',
              child: InkWell(
                key: const Key('cockpit_sidebar_toggle'),
                borderRadius: BorderRadius.circular(8),
                onTap: widget.onToggleCollapse,
                child: Padding(
                  padding: const EdgeInsets.all(9),
                  child: Icon(Icons.menu, size: 18, color: c.text2),
                ),
              ),
            ),
          ),
        ),
        const SizedBox(height: 10),
        for (var i = 0; i < widget.groups.length; i++)
          Padding(
            padding: const EdgeInsets.only(bottom: 7),
            child: Tooltip(
              message: widget.groups[i].label,
              child: InkWell(
                key: Key('cockpit_group_${widget.groups[i].label}'),
                borderRadius: BorderRadius.circular(9),
                hoverColor: c.grassSoft.withValues(alpha: 0.45),
                onTap: widget.onToggleCollapse,
                child: Container(
                  width: 40,
                  height: 40,
                  decoration: BoxDecoration(
                    color: widget.groups[i].contains(widget.currentTab)
                        ? c.grassSoft
                        : Colors.transparent,
                    borderRadius: BorderRadius.circular(9),
                  ),
                  child: Icon(
                    widget.groups[i].icon,
                    size: 19,
                    color: widget.groups[i].contains(widget.currentTab)
                        ? c.grass
                        : c.text2.withValues(alpha: 0.72),
                  ),
                ),
              ),
            ),
          ),
        const Spacer(),
        Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: _themeButton(c),
        ),
      ],
    );
  }

  Widget _themeButton(McColors c) {
    return Tooltip(
      message: widget.isDark ? '切换到浅色主题' : '切换到深色主题',
      child: InkWell(
        key: const Key('cockpit_sidebar_theme'),
        borderRadius: BorderRadius.circular(8),
        onTap: widget.onToggleTheme,
        child: Padding(
          padding: const EdgeInsets.all(8),
          child: Icon(
            widget.isDark ? Icons.light_mode_outlined : Icons.dark_mode_outlined,
            size: 17,
            color: c.text2,
          ),
        ),
      ),
    );
  }
}
