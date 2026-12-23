/// 驾驶舱方案（方案 B）首页：一屏看清全局。
/// 指标接真实数据，不用设计稿里的示意数字；所有入口跳转到现有功能页。
library;

import 'package:material_ui/material_ui.dart';

import 'core/dashboard_layout.dart' show DashboardLayout;
import 'core/task_registry.dart';
import 'ui/theme.dart';

/// 工作台展示的一条游戏实例摘要（由 main 从 LauncherStore 转换而来）。
class DashboardGame {
  const DashboardGame({
    required this.name,
    required this.meta,
    required this.status,
    this.ready = true,
  });

  final String name;
  final String meta;
  final String status;
  final bool ready;
}

class _QuickEntry {
  const _QuickEntry(this.tab, this.icon, this.label, this.desc);
  final int tab;
  final IconData icon;
  final String label;
  final String desc;
}

/// 驾驶舱首页。监听任务注册表，任务开始/结束时指标即时刷新。
class DashboardTab extends StatefulWidget {
  const DashboardTab({
    super.key,
    required this.onNavigate,
    required this.builtinTermCount,
    required this.myTermCount,
    this.javaCount,
    this.games = const [],
    this.layout,
    this.onLayoutChanged,
    this.onCustomizeLayout,
    this.onOpenHelp,
  });

  /// 跳转到内部 tab 索引（由 main 提供，保持索引单一来源）。
  final void Function(int tab) onNavigate;
  final int builtinTermCount;
  final int myTermCount;

  /// null = 尚未探测（游戏中心页未访问过），显示「待检测」而非伪造数字。
  final int? javaCount;
  final List<DashboardGame> games;

  /// 卡片布局；null 时用默认布局（兼容未接配置的测试壳）。
  final DashboardLayout? layout;
  final ValueChanged<DashboardLayout>? onLayoutChanged;
  final VoidCallback? onCustomizeLayout;

  /// 打开帮助中心（页头「？」按钮）。
  final VoidCallback? onOpenHelp;

  @override
  State<DashboardTab> createState() => _DashboardTabState();
}

class _DashboardTabState extends State<DashboardTab> {
  @override
  void initState() {
    super.initState();
    TaskRegistry.instance.addListener(_onTasksChanged);
  }

  @override
  void dispose() {
    TaskRegistry.instance.removeListener(_onTasksChanged);
    super.dispose();
  }

  void _onTasksChanged() {
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final c = McColors.of(context);
    final registry = TaskRegistry.instance;
    final active = registry.activeCount;
    final history = registry.history.take(3).toList();

    return ListView(
      padding: const EdgeInsets.fromLTRB(26, 24, 26, 32),
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('工作台',
                      style: TextStyle(
                          fontSize: 22, fontWeight: FontWeight.w600, color: c.text)),
                  const SizedBox(height: 5),
                  Text('欢迎回来，继续上次的工作',
                      style: TextStyle(fontSize: 13, color: c.muted)),
                ],
              ),
            ),
            if (widget.onLayoutChanged != null) ...[
              IconButton(
                tooltip: '自定义工作台布局',
                icon: const Icon(Icons.dashboard_customize_outlined, size: 18),
                onPressed: widget.onCustomizeLayout,
              ),
              const SizedBox(width: 4),
            ],
            if (widget.onOpenHelp != null) ...[
              IconButton(
                tooltip: '帮助中心（F1）',
                icon: const Icon(Icons.help_outline, size: 18),
                onPressed: widget.onOpenHelp,
              ),
              const SizedBox(width: 4),
            ],
            FilledButton.icon(
              key: const Key('dashboard_start_translate'),
              onPressed: () => widget.onNavigate(10),
              icon: const Icon(Icons.play_arrow, size: 16),
              label: const Text('开始翻译'),
            ),
          ],
        ),
        const SizedBox(height: 22),

        // 卡片按 layout.order 渲染，隐藏项跳过；null 时用默认布局。
        _layoutView(c, active, history),
      ],
    );
  }

  DashboardLayout get _effectiveLayout =>
      widget.layout ?? DashboardLayout.defaults();

  /// 把指标 / 快链 / 面板拆成按 id 分发的 widget，供布局重排。
  Widget _layoutView(McColors c, int active, List<TaskEntry> history) {
    final visible = _effectiveLayout.visibleCards;
    final metricIds = visible
        .where((id) => id.startsWith('metric_'))
        .toList(growable: false);
    final hasQuick = visible.contains('quick_start');
    final panels = visible
        .where((id) => id == 'panel_tasks' || id == 'panel_games')
        .toList(growable: false);

    final metricWidgets = <Widget>[
      for (final id in metricIds) _metricById(c, id, active),
    ];
    final panelWidgets = <Widget>[
      for (final id in panels)
        id == 'panel_tasks'
            ? _recentTasksPanel(c, history)
            : _gamesPanel(c),
    ];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (metricWidgets.isNotEmpty)
          LayoutBuilder(
            builder: (context, constraints) {
              final count = constraints.maxWidth >= 820 ? 4 : 2;
              return GridView.count(
                crossAxisCount: count,
                shrinkWrap: true,
                physics: const NeverScrollableScrollPhysics(),
                mainAxisSpacing: 12,
                crossAxisSpacing: 12,
                childAspectRatio: count == 4 ? 2.0 : 1.7,
                children: metricWidgets,
              );
            },
          ),
        if (metricWidgets.isNotEmpty) const SizedBox(height: 24),
        if (hasQuick) ...[
          _sectionLabel(c, Icons.bolt_outlined, '快速开始'),
          const SizedBox(height: 12),
          LayoutBuilder(
            builder: (context, constraints) {
              final count = constraints.maxWidth >= 760 ? 3 : 2;
              return GridView.count(
                crossAxisCount: count,
                shrinkWrap: true,
                physics: const NeverScrollableScrollPhysics(),
                mainAxisSpacing: 11,
                crossAxisSpacing: 11,
                childAspectRatio: 2.5,
                children: [
                  for (final q in _quickEntries) _quickCard(c, q),
                ],
              );
            },
          ),
          const SizedBox(height: 24),
        ],
        if (panelWidgets.isNotEmpty)
          LayoutBuilder(
            builder: (context, constraints) {
              if (constraints.maxWidth < 720 || panelWidgets.length == 1) {
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (var i = 0; i < panelWidgets.length; i++) ...[
                      if (i > 0) const SizedBox(height: 14),
                      panelWidgets[i],
                    ],
                  ],
                );
              }
              return Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(flex: 3, child: panelWidgets[0]),
                  const SizedBox(width: 14),
                  Expanded(flex: 2, child: panelWidgets[1]),
                ],
              );
            },
          ),
      ],
    );
  }

  Widget _metricById(McColors c, String id, int active) => switch (id) {
        'metric_builtin' => _metric(
            c,
            label: '内置词条',
            value: _formatCount(widget.builtinTermCount),
            sub: 'CFPA 标准词库已内置',
            icon: Icons.translate_outlined,
            highlight: true,
            onTap: () => widget.onNavigate(2)),
        'metric_mine' => _metric(
            c,
            label: '我的词条',
            value: _formatCount(widget.myTermCount),
            sub: '用户词库优先级最高',
            icon: Icons.menu_book_outlined,
            onTap: () => widget.onNavigate(2)),
        'metric_tasks' => _metric(
            c,
            label: '后台任务',
            value: '$active',
            sub: active > 0 ? '$active 个任务进行中' : '当前无进行中任务',
            icon: Icons.bolt_outlined,
            highlight: active > 0,
            onTap: active > 0 ? () => widget.onNavigate(8) : null),
        'metric_java' => _metric(
            c,
            label: 'Java 环境',
            value: widget.javaCount == null ? '—' : '${widget.javaCount}',
            sub: widget.javaCount == null ? '进入游戏中心检测' : '个运行环境已就绪',
            icon: Icons.memory_outlined,
            onTap: () => widget.onNavigate(9)),
        _ => const SizedBox.shrink(),
      };

  static const List<_QuickEntry> _quickEntries = [
    _QuickEntry(9, Icons.sports_esports_outlined, '游戏中心', '扫描并管理游戏版本'),
    _QuickEntry(10, Icons.construction_outlined, '汉化工坊', 'Jar 翻译主流程'),
    _QuickEntry(15, Icons.translate_outlined, '整合包汉化', '整包批量处理'),
    _QuickEntry(2, Icons.language_outlined, '术语表', '管理与导入词库'),
    _QuickEntry(16, Icons.save_outlined, '存档管理', '备份与恢复'),
    _QuickEntry(17, Icons.health_and_safety_outlined, 'Mod 体检', '依赖与冲突检查'),
  ];

  Widget _metric(
    McColors c, {
    required String label,
    required String value,
    required String sub,
    required IconData icon,
    bool highlight = false,
    VoidCallback? onTap,
  }) {
    final accent = highlight ? c.grass : c.text;
    return InkWell(
      key: Key('dashboard_metric_$label'),
      onTap: onTap,
      borderRadius: BorderRadius.circular(12),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
        decoration: BoxDecoration(
          color: c.card,
          border: Border.all(color: c.line),
          borderRadius: BorderRadius.circular(12),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                    child: Text(label,
                        style: TextStyle(fontSize: 12, color: c.muted))),
                Icon(icon, size: 17, color: c.muted),
              ],
            ),
            const SizedBox(height: 9),
            Text(value,
                style: TextStyle(fontSize: 25, fontWeight: FontWeight.w500, color: accent)),
            const SizedBox(height: 2),
            Text(sub,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 11, color: c.muted)),
          ],
        ),
      ),
    );
  }

  Widget _quickCard(McColors c, _QuickEntry entry) {
    return InkWell(
      key: Key('dashboard_quick_${entry.tab}'),
      onTap: () => widget.onNavigate(entry.tab),
      borderRadius: BorderRadius.circular(11),
      child: Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: c.card,
          border: Border.all(color: c.line),
          borderRadius: BorderRadius.circular(11),
        ),
        child: Row(
          children: [
            Container(
              width: 46,
              height: 46,
              decoration: BoxDecoration(
                color: c.grassSoft,
                borderRadius: BorderRadius.circular(11),
              ),
              child: Icon(entry.icon, size: 25, color: c.grass),
            ),
            const SizedBox(width: 13),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(entry.label,
                      style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600, color: c.text)),
                  const SizedBox(height: 3),
                  Text(entry.desc,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 11, color: c.muted)),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _sectionLabel(McColors c, IconData icon, String text) {
    return Row(
      children: [
        Icon(icon, size: 16, color: c.grass),
        const SizedBox(width: 8),
        Text(text,
            style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: c.text)),
      ],
    );
  }

  Widget _panel(McColors c, {required IconData icon, required String title, required Widget child}) {
    return Container(
      decoration: BoxDecoration(
        color: c.card,
        border: Border.all(color: c.line),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 13, 16, 13),
            child: Row(
              children: [
                Icon(icon, size: 15, color: c.muted),
                const SizedBox(width: 8),
                Text(title,
                    style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: c.text)),
              ],
            ),
          ),
          Container(height: 1, color: c.line2),
          child,
        ],
      ),
    );
  }

  Widget _recentTasksPanel(McColors c, List<TaskEntry> history) {
    final rows = <Widget>[
      if (history.isEmpty)
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 26),
          child: Center(
            child: Text('暂无任务，开始一次翻译吧',
                style: TextStyle(fontSize: 12, color: c.muted)),
          ),
        )
      else
        for (final t in history)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 11),
            child: Row(
              children: [
                Container(
                  width: 30,
                  height: 30,
                  decoration: BoxDecoration(
                    color: c.card2,
                    borderRadius: BorderRadius.circular(7),
                  ),
                  child: Icon(Icons.task_alt_outlined, size: 16, color: c.text2),
                ),
                const SizedBox(width: 11),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(t.label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: 12.5, color: c.text)),
                      const SizedBox(height: 3),
                      Text(_taskDetail(t),
                          style: TextStyle(fontSize: 11, color: c.muted)),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                Text(_taskStatus(t),
                    style: TextStyle(fontSize: 11, color: c.grass)),
              ],
            ),
          ),
    ];
    return _panel(
      c,
      icon: Icons.bolt_outlined,
      title: '最近任务',
      child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: rows),
    );
  }

  Widget _gamesPanel(McColors c) {
    final games = widget.games.take(3).toList();
    final rows = <Widget>[
      if (games.isEmpty)
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 26),
          child: Center(
            child: Text('尚未扫描到游戏版本',
                style: TextStyle(fontSize: 12, color: c.muted)),
          ),
        )
      else
        for (final g in games)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 11),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(g.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: 12.5, color: c.text)),
                      const SizedBox(height: 3),
                      Text(g.meta,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: 11, color: c.muted)),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                Text(g.status,
                    style: TextStyle(
                        fontSize: 11, color: g.ready ? c.grass : c.gold)),
              ],
            ),
          ),
    ];
    return _panel(
      c,
      icon: Icons.sports_esports_outlined,
      title: '游戏与版本',
      child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: rows),
    );
  }

  /// 千分位显示，保留完整数值（如内置词条 100,410 而非「10万」）。
  static String _formatCount(int n) {
    final s = n.toString();
    final buf = StringBuffer();
    for (var i = 0; i < s.length; i++) {
      if (i > 0 && (s.length - i) % 3 == 0) buf.write(',');
      buf.write(s[i]);
    }
    return buf.toString();
  }

  static String _taskStatus(TaskEntry t) {
    if (!t.isRunning) return '已结束';
    final p = t.progress;
    return p == null ? '进行中' : '${(p * 100).round()}%';
  }

  static String _taskDetail(TaskEntry t) {
    final p = t.progress;
    return t.isRunning
        ? (p == null ? '进行中' : '进度 ${(p * 100).round()}%')
        : '最近完成';
  }
}
