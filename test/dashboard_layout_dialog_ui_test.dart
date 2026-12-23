/// 工作台布局编辑对话框：勾选显隐、上下排序、套预设、存自定义预设。
///
/// 这个对话框此前没有任何 widget 测试，而它直接决定工作台显示哪些卡片，
/// 且带「草稿 + 应用」两层状态：取消必须不落盘、上移下移只改草稿。
library;

import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/app_config.dart';
import 'package:mc_localizer_flutter/core/dashboard_layout.dart';
import 'package:mc_localizer_flutter/dashboard_layout_dialog.dart';
import 'package:mc_localizer_flutter/ui/theme.dart';

import 'support/temp_cleanup.dart';

void main() {
  late Directory tmp;
  late AppConfig cfg;
  late List<DashboardLayout> saved;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('dash_layout_dlg');
    cfg = AppConfig(dataDir: tmp.path);
    saved = <DashboardLayout>[];
  });

  tearDown(() => deleteTempDirQuietly(tmp));

  Future<void> openDialog(WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: buildMcTheme(Brightness.dark),
        home: Scaffold(
          body: Builder(
            builder: (ctx) => TextButton(
              onPressed: () => showDialog<void>(
                context: ctx,
                builder: (_) => DashboardLayoutDialog(
                  cfg: cfg,
                  onSave: saved.add,
                ),
              ),
              child: const Text('打开'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();
  }

  Finder rowOf(String id) =>
      find.widgetWithText(ListTile, kDashboardCardLabels[id]!);

  Finder checkboxOf(String id) => find.descendant(
        of: rowOf(id),
        matching: find.byType(Checkbox),
      );

  /// 卡片列表是懒加载 ListView，屏幕外的行不会构建；断言前先滚到该行。
  Future<void> reveal(WidgetTester tester, Finder target) async {
    final scrollable = find.byWidgetPredicate(
      (w) => w is Scrollable && w.axisDirection == AxisDirection.down,
    );
    await tester.scrollUntilVisible(target, 80, scrollable: scrollable.first);
    await tester.pumpAndSettle();
  }

  testWidgets('七张卡片全部列出且默认勾选', (tester) async {
    await openDialog(tester);

    expect(find.text('自定义工作台'), findsOneWidget);
    expect(find.byType(ListTile), findsWidgets);
    for (final id in kDashboardCardIds) {
      await reveal(tester, rowOf(id));
      expect(rowOf(id), findsOneWidget, reason: '缺少卡片行：$id');
      expect(
        tester.widget<Checkbox>(checkboxOf(id)).value,
        isTrue,
        reason: '默认布局应全部可见：$id',
      );
    }
  });

  testWidgets('取消勾选只改草稿，点取消不触发保存', (tester) async {
    await openDialog(tester);

    await tester.tap(checkboxOf('quick_start'));
    await tester.pumpAndSettle();
    expect(tester.widget<Checkbox>(checkboxOf('quick_start')).value, isFalse);

    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();

    expect(saved, isEmpty, reason: '取消不能落盘');
    expect(cfg.dashboardLayout.isVisible('quick_start'), isTrue);
    expect(find.text('自定义工作台'), findsNothing);
  });

  testWidgets('上移改顺序，应用后把草稿交给 onSave', (tester) async {
    await openDialog(tester);

    // 默认第二位 metric_mine 上移一位，与 metric_builtin 交换。
    await tester.tap(
      find.descendant(of: rowOf('metric_mine'), matching: find.byTooltip('上移')),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('应用'));
    await tester.pumpAndSettle();

    expect(saved, hasLength(1));
    expect(saved.single.order.take(2).toList(), ['metric_mine', 'metric_builtin']);
    expect(saved.single.order, hasLength(kDashboardCardIds.length));
    expect(find.text('自定义工作台'), findsNothing, reason: '应用后应关闭对话框');
  });

  testWidgets('套用内置预设「汉化优先」后应用，顺序与隐藏项跟预设一致', (tester) async {
    await openDialog(tester);

    await tester.tap(find.text('汉化优先'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('应用'));
    await tester.pumpAndSettle();

    final preset = builtinDashboardPresets()
        .firstWhere((p) => p.name == '汉化优先')
        .layout;
    expect(saved.single.order, preset.order);
    expect(saved.single.hidden.toSet(), preset.hidden.toSet());
  });

  testWidgets('保存当前布局为预设：写入 cfg 并出现在预设条里', (tester) async {
    await openDialog(tester);
    expect(cfg.dashboardPresets, isEmpty);

    await tester.tap(find.text('保存当前布局为预设'));
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(TextField), '我的布局');
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();

    expect(cfg.dashboardPresets, hasLength(1));
    expect(cfg.dashboardPresets.single.name, '我的布局');
    expect(find.text('我的布局'), findsOneWidget, reason: '新预设应立刻出现在横向预设条');
  });

  testWidgets('预设名留空时不新增预设', (tester) async {
    await openDialog(tester);

    await tester.tap(find.text('保存当前布局为预设'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();

    expect(cfg.dashboardPresets, isEmpty);
  });
}
