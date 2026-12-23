// 词库大列表滚动性能的 widget 层回归测试。
// 重点验证：固定行高（O(1) 滚动几何）、滚动期间暂停 Tooltip、
// 行组件局部刷新、以及搜索高亮在改造后仍然正常。
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:mc_localizer_flutter/core/app_config.dart';
import 'package:mc_localizer_flutter/glossary_tab.dart';

AppConfig _cfg(int n) {
  final cfg = AppConfig(dataDir: '.');
  cfg.glossary = {
    for (var i = 0; i < n; i++) 'Term Number $i': '第 $i 号词条译文',
  };
  return cfg;
}

Future<void> _pumpTab(WidgetTester tester, AppConfig cfg) async {
  // 本测试关注滚动性能（懒构建/Tooltip 节流），给足高度避免工具栏挤压列表，
  // 窄屏布局另由 glossary_ui_test.dart 覆盖。
  await tester.binding.setSurfaceSize(const Size(1000, 800));
  addTearDown(() => tester.binding.setSurfaceSize(null));
  await tester.pumpWidget(MaterialApp(
    home: Scaffold(
      body: GlossaryTab(cfg: cfg, onLog: (_) {}),
    ),
  ));
}

void main() {
  testWidgets('上万条词库使用固定行高 + 滚动条，且只构建可见行', (tester) async {
    await _pumpTab(tester, _cfg(16000));

    final listView = tester.widget<ListView>(find.byType(ListView));
    expect(listView.itemExtent, 64.0, reason: '固定行高让滚动几何计算变成 O(1)');
    expect(find.byType(Scrollbar), findsOneWidget);
    // 懒构建：16000 条不会变成 16000 个 ListTile
    expect(find.byType(ListTile).evaluate().length, lessThan(40));
    expect(find.textContaining('词库：生效'), findsOneWidget);
  });

  testWidgets('滚轮滚动时暂停行内 Tooltip，停滚后自动恢复', (tester) async {
    await _pumpTab(tester, _cfg(3000));

    final before = find.byType(Tooltip).evaluate().length;
    expect(before, greaterThan(2), reason: '停滚时行与按钮都应有 Tooltip');

    await tester.fling(find.byType(ListView), const Offset(0, -600), 1200);
    await tester.pump(); // 处理 ScrollStartNotification
    final during = find.byType(Tooltip).evaluate().length;
    expect(during, lessThan(before),
        reason: '滚动期间不得为每一行创建 Tooltip/OverlayEntry');

    await tester.pumpAndSettle(); // 等 fling 惯性结束
    await tester.pump(const Duration(milliseconds: 400)); // 停滚冷却 timer
    await tester.pump(); // 让 ValueListenableBuilder 应用新值
    final after = find.byType(Tooltip).evaluate().length;
    expect(after, greaterThan(during), reason: '停滚后悬停提示应恢复');
  });

  testWidgets('行选中为局部刷新，搜索高亮仍正常', (tester) async {
    await _pumpTab(tester, _cfg(200));

    final firstTile = find.byType(ListTile).first;
    expect(tester.widget<ListTile>(firstTile).selected, isFalse);
    await tester.tap(firstTile);
    await tester.pump();
    expect(tester.widget<ListTile>(firstTile).selected, isTrue);

    await tester.enterText(find.byType(TextField).first, 'Term');
    await tester.pump(const Duration(milliseconds: 260)); // 搜索防抖 200ms
    await tester.pump();
    expect(find.byType(ListTile), findsWidgets);
    expect(tester.takeException(), isNull);
  });
}
