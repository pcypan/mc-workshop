// 圆角配置覆盖：buildMcTheme(cardRadius:) 应同时作用于主题扩展，
// 且 McCard / McCardBox / McKpiStrip / McStepper 等组件读取扩展值，
// 不再写死 mcCardRadius。
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/ui/theme.dart';
import 'package:mc_localizer_flutter/ui/widgets.dart';

void main() {
  Widget shell(Widget child, {double? cardRadius}) {
    return MaterialApp(
      theme: buildMcTheme(
        Brightness.dark,
        cardRadius: cardRadius ?? mcCardRadius,
      ),
      home: Scaffold(body: child),
    );
  }

  /// 收集整棵树里所有 Container 的圆角值。
  List<double> allRadii(WidgetTester tester) {
    final containers = tester.widgetList<Container>(find.byType(Container));
    return containers
        .map((c) => c.decoration)
        .whereType<BoxDecoration>()
        .map((d) => d.borderRadius)
        .whereType<BorderRadius>()
        .map((r) => r.topLeft.x)
        .toList();
  }

  testWidgets('McShapeTheme.of 读取主题扩展里的圆角', (WidgetTester tester) async {
    await tester.pumpWidget(shell(const SizedBox(), cardRadius: 20));
    final c = McShapeTheme.of(tester.element(find.byType(SizedBox)));
    expect(c, 20);
  });

  testWidgets('未注入扩展时回退默认 12px', (WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) {
              final c = McShapeTheme.of(context);
              expect(c, mcCardRadius);
              return const SizedBox();
            },
          ),
        ),
      ),
    );
  });

  testWidgets('McCardBox 圆角随 cardRadius 配置变化', (WidgetTester tester) async {
    await tester.pumpWidget(
      shell(
        const McCardBox(child: SizedBox(width: 60, height: 40)),
        cardRadius: 24,
      ),
    );
    final radii = allRadii(tester);
    expect(radii, contains(24));
    expect(radii, isNot(contains(mcCardRadius)));
  });

  testWidgets('McKpiStrip 圆角随 cardRadius 配置变化', (WidgetTester tester) async {
    await tester.pumpWidget(
      shell(
        const McKpiStrip(items: [('标签', '值', '单位')]),
        cardRadius: 30,
      ),
    );
    expect(allRadii(tester), contains(30));
  });

  testWidgets('McStepper 圆角随 cardRadius 配置变化', (WidgetTester tester) async {
    await tester.pumpWidget(
      shell(
        const McStepper(labels: ['一', '二'], activeIndex: 0),
        cardRadius: 18,
      ),
    );
    expect(allRadii(tester), contains(18));
  });
}