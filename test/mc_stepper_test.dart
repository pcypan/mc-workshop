import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/ui/theme.dart';
import 'package:mc_localizer_flutter/ui/widgets.dart';

void main() {
  testWidgets('McStepper 渲染全部步骤标签且不溢出', (tester) async {
    const labels = ['选择目录', '扫描 Mod', '翻译', '导出', '应用'];
    await tester.pumpWidget(MaterialApp(
      theme: buildMcTheme(Brightness.light),
      home: const Scaffold(
        body: SingleChildScrollView(child: McStepper(labels: labels, activeIndex: 2)),
      ),
    ));
    for (final label in labels) {
      expect(find.text(label), findsOneWidget);
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('McStepper 不同 activeIndex 都能渲染', (tester) async {
    for (var i = 0; i < 5; i++) {
      await tester.pumpWidget(MaterialApp(
        theme: buildMcTheme(Brightness.dark, accent: McAccent.purple),
        home: Scaffold(
          body: McStepper(
            labels: const ['一', '二', '三', '四', '五'],
            activeIndex: i,
          ),
        ),
      ));
      expect(tester.takeException(), isNull);
    }
  });
}
