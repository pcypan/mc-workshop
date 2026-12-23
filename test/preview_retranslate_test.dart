// 译后校对工作台回归：预览对话框的单条重译与人工编辑回传。
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:mc_localizer_flutter/preview_dialog.dart';

Future<void> _pump(
  WidgetTester tester,
  Widget dialog,
) async {
  await tester.binding.setSurfaceSize(const Size(1000, 700));
  await tester.pumpWidget(MaterialApp(
    theme: ThemeData(brightness: Brightness.dark),
    home: Scaffold(body: Builder(builder: (_) => dialog)),
  ));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('未传 onRetranslate 时不显示单条重译按钮', (tester) async {
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await _pump(
      tester,
      PreviewDialog(
        title: '预览',
        source: {'k1': 'Hello'},
        translation: {'k1': '你好'},
        glossary: const {},
        onConfirm: (_) {},
      ),
    );
    expect(find.byIcon(Icons.replay), findsNothing);
  });

  testWidgets('单条重译只更新目标条目，不改其他译文', (tester) async {
    addTearDown(() => tester.binding.setSurfaceSize(null));
    Map<String, String> confirmed = {};
    final retranslated = <String>[];
    await _pump(
      tester,
      PreviewDialog(
        title: '预览',
        source: {'k1': 'Hello', 'k2': 'World'},
        translation: {'k1': '你好', 'k2': '世界'},
        glossary: const {},
        onConfirm: (m) => confirmed = m,
        onRetranslate: (key, source) async {
          retranslated.add(key);
          return '重译-$source';
        },
      ),
    );

    expect(find.byIcon(Icons.replay), findsNWidgets(2));
    // 点第一条的重译按钮
    await tester.tap(find.byIcon(Icons.replay).first);
    await tester.pumpAndSettle();

    expect(retranslated, ['k1']);
    expect(find.text('重译-Hello'), findsOneWidget);
    await tester.tap(find.text('确认并打包'));
    await tester.pumpAndSettle();
    expect(confirmed['k1'], '重译-Hello');
    expect(confirmed['k2'], '世界');
  });

  testWidgets('人工编辑的条目通过 onEdited 回传', (tester) async {
    addTearDown(() => tester.binding.setSurfaceSize(null));
    Map<String, String>? edited;
    await _pump(
      tester,
      PreviewDialog(
        title: '预览',
        source: {'k1': 'Hello'},
        translation: {'k1': '你好'},
        glossary: const {},
        onConfirm: (_) {},
        onEdited: (m) => edited = m,
      ),
    );
    // 第一个 TextField 是筛选框，第二个是译文编辑框
    final fields = find.byType(TextField);
    await tester.enterText(fields.at(1), '您好');
    await tester.pump();
    await tester.tap(find.text('确认并打包'));
    await tester.pumpAndSettle();
    expect(edited, isNotNull);
    expect(edited!['k1'], '您好');
  });
}
