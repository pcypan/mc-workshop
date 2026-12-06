/// 驾驶舱方案（方案 B）左侧栏：212px 展开 / 56px 折叠，按分组组织全部功能入口。
library;

import 'package:flutter/material.dart';

import 'theme.dart';

/// 侧栏中的一个跳转入口。
class CockpitNavItem {
  const CockpitNavItem({
    required this.label,
    required this.tab,
    required this.icon,
    this.activeTabs,
    this.badge,
  });

  final String label;
  final int tab;
  final IconData icon;

  /// 同类页面（如 Mod/资源包/光影下载）共用同一个入口的高亮集合。
  final Set<int>? activeTabs;
  final int? badge;

  bool isActive(int current) =>
      activeTabs != null ? activeTabs!.contains(current) : current == tab;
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

/// 驾驶舱侧栏。分组展开状态由外部持有，切页/折叠不丢失。
class CockpitSidebar extends StatelessWidget {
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
  Widget build(BuildContext context) {
    final c = McColors.of(context);
    // 固定宽度切换（212↔56）。曾用 AnimatedContainer 做宽度补间，
    // 动画中间态会把导航行压到十几像素并触发 RenderFlex 溢出；
    // 桌面端瞬时切换更干净，也不影响任何交互。
    return Container(
      width: collapsed ? 56 : 212,
      decoration: BoxDecoration(
        color: c.rail,
        border: Border(right: BorderSide(color: c.line)),
      ),
      child: collapsed ? _rail(c) : _expanded(c),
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
                  onTap: onToggleCollapse,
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
        Expanded(
          // 用 SingleChildScrollView 而非 ListView：入口总数仅 23 项，
          // 全部构建可保证底部「系统」组始终在树里（测试与键盘导航都依赖这点）。
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(9, 10, 9, 10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (var i = 0; i < groups.length; i++) _group(c, i, groups[i]),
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
              Text(footerLine,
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

  Widget _group(McColors c, int index, CockpitNavGroup g) {
    final expanded = expandedGroups.contains(index);
    final active = g.contains(currentTab);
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
              onTap: () => onToggleGroup(index),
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
    final on = item.isActive(currentTab);
    return InkWell(
      key: Key('cockpit_nav_${item.tab}'),
      borderRadius: BorderRadius.circular(7),
      hoverColor: c.grassSoft.withValues(alpha: 0.45),
      onTap: () => onNavigate(item.tab),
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
                onTap: onToggleCollapse,
                child: Padding(
                  padding: const EdgeInsets.all(9),
                  child: Icon(Icons.menu, size: 18, color: c.text2),
                ),
              ),
            ),
          ),
        ),
        const SizedBox(height: 10),
        for (var i = 0; i < groups.length; i++)
          Padding(
            padding: const EdgeInsets.only(bottom: 7),
            child: Tooltip(
              message: groups[i].label,
              child: InkWell(
                key: Key('cockpit_group_${groups[i].label}'),
                borderRadius: BorderRadius.circular(9),
                hoverColor: c.grassSoft.withValues(alpha: 0.45),
                onTap: onToggleCollapse,
                child: Container(
                  width: 40,
                  height: 40,
                  decoration: BoxDecoration(
                    color: groups[i].contains(currentTab)
                        ? c.grassSoft
                        : Colors.transparent,
                    borderRadius: BorderRadius.circular(9),
                  ),
                  child: Icon(
                    groups[i].icon,
                    size: 19,
                    color: groups[i].contains(currentTab)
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
      message: isDark ? '切换到浅色主题' : '切换到深色主题',
      child: InkWell(
        key: const Key('cockpit_sidebar_theme'),
        borderRadius: BorderRadius.circular(8),
        onTap: onToggleTheme,
        child: Padding(
          padding: const EdgeInsets.all(8),
          child: Icon(
            isDark ? Icons.light_mode_outlined : Icons.dark_mode_outlined,
            size: 17,
            color: c.text2,
          ),
        ),
      ),
    );
  }
}
