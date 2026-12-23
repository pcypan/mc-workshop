/// 工作台布局编辑：卡片显隐 / 上下排序 / 套用内置与自定义预设。
library;

import 'package:material_ui/material_ui.dart';

import 'core/app_config.dart' show AppConfig;
import 'core/dashboard_layout.dart'
    show
        DashboardLayout,
        DashboardPreset,
        builtinDashboardPresets,
        kDashboardCardIds,
        kDashboardCardLabels;
import 'ui/theme.dart';

class DashboardLayoutDialog extends StatefulWidget {
  const DashboardLayoutDialog({
    super.key,
    required this.cfg,
    required this.onSave,
  });

  final AppConfig cfg;
  final ValueChanged<DashboardLayout> onSave;

  @override
  State<DashboardLayoutDialog> createState() => _DashboardLayoutDialogState();
}

class _DashboardLayoutDialogState extends State<DashboardLayoutDialog> {
  late DashboardLayout _draft;

  @override
  void initState() {
    super.initState();
    _draft = DashboardLayout(
      order: widget.cfg.dashboardLayout.order,
      hidden: widget.cfg.dashboardLayout.hidden,
    );
  }

  IconData _icon(String id) => switch (id) {
        'metric_builtin' || 'metric_mine' => Icons.menu_book_outlined,
        'metric_tasks' => Icons.bolt_outlined,
        'metric_java' => Icons.memory_outlined,
        'quick_start' => Icons.bolt_outlined,
        'panel_tasks' => Icons.history_toggle_off_outlined,
        'panel_games' => Icons.sports_esports_outlined,
        _ => Icons.widgets_outlined,
      };

  @override
  Widget build(BuildContext context) {
    final c = McColors.of(context);
    final presets = [...builtinDashboardPresets(), ...widget.cfg.dashboardPresets];

    return AlertDialog(
      title: Row(
        children: [
          Icon(Icons.dashboard_customize_outlined, size: 18, color: c.grass),
          const SizedBox(width: 8),
          const Text('自定义工作台', style: TextStyle(fontSize: 15)),
        ],
      ),
      content: SizedBox(
        width: 440,
        height: 430,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              '勾选要显示的卡片，用 ↑↓ 调整顺序；关闭的卡片仍保留数据，随时可重新打开。',
              style: TextStyle(fontSize: 11, color: c.muted, height: 1.5),
            ),
            const SizedBox(height: 8),
            Text('布局预设', style: TextStyle(fontSize: 11.5, color: c.text2)),
            const SizedBox(height: 5),
            SizedBox(
              height: 32,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                itemCount: presets.length,
                separatorBuilder: (_, _) => const SizedBox(width: 6),
                itemBuilder: (_, i) {
                  final p = presets[i];
                  return OutlinedButton(
                    onPressed: () => setState(() {
                      _draft = DashboardLayout(
                        order: p.layout.order,
                        hidden: p.layout.hidden,
                      );
                    }),
                    child: Text(p.name, style: const TextStyle(fontSize: 11)),
                  );
                },
              ),
            ),
            const SizedBox(height: 10),
            Expanded(
              child: Container(
                decoration: BoxDecoration(
                  border: Border.all(color: c.line),
                  borderRadius: BorderRadius.circular(6),
                ),
                child: ListView.builder(
                  itemCount: kDashboardCardIds.length,
                  itemBuilder: (_, i) {
                    final id = kDashboardCardIds[i];
                    final visible = _draft.isVisible(id);
                    return ListTile(
                      dense: true,
                      leading: Icon(
                        _icon(id),
                        size: 16,
                        color: visible ? c.grass : c.muted,
                      ),
                      title: Text(
                        kDashboardCardLabels[id] ?? id,
                        style: TextStyle(
                          fontSize: 12,
                          color: visible ? c.text : c.muted,
                        ),
                      ),
                      trailing: SizedBox(
                        // 两个图标按钮各 30（主题 minimumSize）但 Flutter 会把
                        // 点击热区补足到 48，加 Checkbox 48 共 144；原来的 92
                        // 溢出 52px，右侧勾选框会被裁掉。
                        width: 144,
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            IconButton(
                              tooltip: '上移',
                              icon: const Icon(Icons.arrow_upward, size: 15),
                              onPressed: () =>
                                  setState(() => _draft = _draft.move(id, -1)),
                            ),
                            IconButton(
                              tooltip: '下移',
                              icon: const Icon(Icons.arrow_downward, size: 15),
                              onPressed: () =>
                                  setState(() => _draft = _draft.move(id, 1)),
                            ),
                            Checkbox(
                              value: visible,
                              onChanged: (_) =>
                                  setState(() => _draft = _draft.toggle(id)),
                            ),
                          ],
                        ),
                      ),
                    );
                  },
                ),
              ),
            ),
            const SizedBox(height: 6),
            OutlinedButton.icon(
              onPressed: () async {
                final name = await showDialog<String>(
                  context: context,
                  builder: (ctx) {
                    final ctl = TextEditingController();
                    return AlertDialog(
                      title: const Text('保存为预设', style: TextStyle(fontSize: 15)),
                      content: TextField(
                        controller: ctl,
                        autofocus: true,
                        decoration: const InputDecoration(
                          hintText: '预设名称',
                          border: OutlineInputBorder(),
                        ),
                      ),
                      actions: [
                        TextButton(
                          onPressed: () => Navigator.pop(ctx),
                          child: const Text('取消'),
                        ),
                        FilledButton(
                          onPressed: () => Navigator.pop(ctx, ctl.text.trim()),
                          child: const Text('保存'),
                        ),
                      ],
                    );
                  },
                );
                if (name == null || name.isEmpty) return;
                widget.cfg.dashboardPresets.add(
                  DashboardPreset(
                    name: name,
                    layout: DashboardLayout(
                      order: _draft.order,
                      hidden: _draft.hidden,
                    ),
                  ),
                );
                if (mounted) setState(() {});
              },
              icon: const Icon(Icons.save_outlined, size: 15),
              label: const Text('保存当前布局为预设'),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: () {
            widget.onSave(_draft);
            Navigator.pop(context);
          },
          child: const Text('应用'),
        ),
      ],
    );
  }
}
