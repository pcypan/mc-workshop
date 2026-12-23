// 词库页交互打磨回归：空态区分「无词条 / 筛选无结果」+ 清空筛选入口、
// 以及筛选工具栏/操作按钮行在窄屏下改 Wrap 后无溢出。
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

Future<void> _pump(WidgetTester tester, AppConfig cfg) async {
  await tester.pumpWidget(MaterialApp(
    theme: ThemeData(brightness: Brightness.dark),
    home: Scaffold(body: SizedBox.expand(child: GlossaryTab(cfg: cfg, onLog: (_) {}))),
  ));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('空词库显示「词库还没有术语」且无清空按钮', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1280, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await _pump(tester, _cfg(0));
    expect(find.text('词库还没有术语'), findsOneWidget);
    expect(find.text('清空筛选'), findsNothing);
  });

  testWidgets('搜索无命中显示「没有匹配的术语」并给清空筛选入口', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1280, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await _pump(tester, _cfg(3));
    // 找到搜索框（词库页第一个 TextField）输入不可能命中的词。
    final field = find.byType(TextField).first;
    await tester.enterText(field, 'zzz_no_such_term_zzz');
    await tester.pumpAndSettle(const Duration(milliseconds: 400));
    expect(find.text('没有匹配的术语'), findsOneWidget);
    expect(find.text('清空筛选'), findsOneWidget);

    // 点清空筛选后恢复列表。
    await tester.tap(find.text('清空筛选'));
    await tester.pumpAndSettle();
    expect(find.text('没有匹配的术语'), findsNothing);
  });

  for (final (label, size) in <(String, Size)>[
    ('宽屏', const Size(1280, 800)),
    ('窄屏', const Size(760, 620)),
  ]) {
    testWidgets('词库工具栏与操作行渲染无溢出（$label）', (tester) async {
      await tester.binding.setSurfaceSize(size);
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await _pump(tester, _cfg(5));
      expect(find.text('类型：'), findsOneWidget);
      expect(find.text('翻译选中'), findsOneWidget);
      expect(find.text('词库自检'), findsOneWidget);
      expect(tester.takeException(), isNull);

      // 来源与合规：状态栏给出入口，弹窗内展示条数口径与协议要点。
      await tester.tap(find.byKey(const Key('glossary_source_info')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('glossary_source_panel')), findsOneWidget);
      expect(find.textContaining('CFPA 内置'), findsOneWidget);
      expect(find.textContaining('CC BY-NC-SA 4.0'), findsOneWidget);
      await tester.tap(find.text('关闭'));
      await tester.pumpAndSettle();
    });
  }
}
