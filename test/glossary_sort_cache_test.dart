// 预排序缓存的正确性回归：
// - 排序基底只排序一次，但切排序方式/视图/搜索/类型筛选后顺序与结果必须正确；
// - 词库编辑（statsChanged）与忽略切换要让缓存失效，不能显示旧译文/旧状态。
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:mc_localizer_flutter/core/app_config.dart';
import 'package:mc_localizer_flutter/core/glossary_audit.dart';
import 'package:mc_localizer_flutter/glossary_tab.dart';

AppConfig _cfg() {
  final cfg = AppConfig(dataDir: '.');
  cfg.glossarySort = GlossarySort.enAsc.name;
  cfg.glossary = {
    'zebra': '斑马',
    'apple': '苹果',
    'mango': '芒果',
    'banana tree': '香蕉树',
  };
  return cfg;
}

Future<void> _pump(WidgetTester tester, AppConfig cfg) async {
  await tester.binding.setSurfaceSize(const Size(1280, 900));
  await tester.pumpWidget(MaterialApp(
    home: Scaffold(body: GlossaryTab(cfg: cfg, onLog: (_) {})),
  ));
  await tester.pumpAndSettle();
}

/// 按屏幕顺序读出可见行的英文键（ValueKey 形如 'user|apple'）。
/// key 挂在行组件上而不是 ListTile 上，这里按 key 前缀筛出词库行。
List<String> _visibleEn(WidgetTester tester) => tester
    .widgetList<Widget>(find.byWidgetPredicate(
      (w) => w.key is ValueKey<String> &&
          (w.key as ValueKey<String>).value.startsWith('user|'),
    ))
    .map((w) => (w.key! as ValueKey<String>).value.split('|').last)
    .toList();

void main() {
  testWidgets('排序基底缓存：切换排序方向后结果顺序正确', (tester) async {
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final cfg = _cfg();
    await _pump(tester, cfg);

    expect(_visibleEn(tester), ['apple', 'banana tree', 'mango', 'zebra']);

    // 切到英文降序：cache key 变化必须重排，不能沿用升序基底。
    await tester.tap(find.byType(DropdownButton<GlossarySort>));
    await tester.pumpAndSettle();
    await tester.tap(find.text(glossarySortLabel(GlossarySort.enDesc)).last);
    await tester.pumpAndSettle();

    expect(_visibleEn(tester), ['zebra', 'mango', 'banana tree', 'apple']);
  });

  testWidgets('排序基底缓存：搜索只过滤基底，命中结果保持已选排序', (tester) async {
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await _pump(tester, _cfg());

    await tester.enterText(find.byType(TextField).first, 'a');
    await tester.pump(const Duration(milliseconds: 260));
    await tester.pumpAndSettle();

    // 四条的英文都含 a；顺序仍须按 enAsc，而不是 Map 插入序。
    expect(_visibleEn(tester), ['apple', 'banana tree', 'mango', 'zebra']);
  });

  testWidgets('排序基底缓存：词库编辑后失效，显示新译文', (tester) async {
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final cfg = _cfg();
    await _pump(tester, cfg);

    // 通过「新增词条」入口覆盖 apple 的译文（statsChanged=true 路径）。
    final fields = find.byType(TextField);
    await tester.enterText(fields.at(1), 'apple');
    await tester.enterText(fields.at(2), '青苹果');
    await tester.tap(find.byIcon(Icons.add).first);
    await tester.pumpAndSettle();

    expect(cfg.glossary['apple'], '青苹果');
    expect(find.textContaining('青苹果'), findsWidgets);
  });
}
