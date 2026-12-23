/// 日志页增强测试：搜索、级别过滤、复制、空态。
library;

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/log_tab.dart';
import 'package:mc_localizer_flutter/ui/theme.dart';
import 'package:mc_localizer_flutter/ui/widgets.dart';

Widget wrap(Widget child) => MaterialApp(
      theme: ThemeData(brightness: Brightness.dark),
      home: Scaffold(body: SizedBox.expand(child: child)),
    );

void main() {
  const sampleLog = '''
[10:00:01] 开始汉化
[10:00:02] ✓ 翻译完成 12 条
[10:00:03] ⚠ 网络超时：重试中
[10:00:04] 写出 JSON
[10:00:05] 失败：占位符校验未通过
''';
  const issues = ['⚠ 网络超时', '⚠ 占位符校验未通过'];

  testWidgets('搜索框过滤日志行', (tester) async {
    await tester.pumpWidget(wrap(const LogTab(log: sampleLog, issues: issues)));
    await tester.pumpAndSettle();

    // 过滤前应能看到「写出 JSON」。
    expect(find.textContaining('写出 JSON'), findsOneWidget);

    await tester.enterText(find.byKey(const Key('log_search')), '超时');
    await tester.pumpAndSettle();
    expect(find.textContaining('超时'), findsWidgets);
    expect(find.textContaining('写出 JSON'), findsNothing);

    // 清空后恢复全部。
    await tester.enterText(find.byKey(const Key('log_search')), '');
    await tester.pumpAndSettle();
    expect(find.textContaining('写出 JSON'), findsOneWidget);
  });

  testWidgets('级别过滤只显示警告/错误', (tester) async {
    await tester.pumpWidget(wrap(const LogTab(log: sampleLog, issues: issues)));
    await tester.pumpAndSettle();

    final dropdown = find.byKey(const Key('log_level_filter'));
    await tester.tap(dropdown);
    await tester.pumpAndSettle();
    await tester.tap(find.text('警告/错误').last);
    await tester.pumpAndSettle();

    expect(find.textContaining('网络超时'), findsWidgets);
    expect(find.textContaining('占位符校验未通过'), findsWidgets);
    expect(find.textContaining('写出 JSON'), findsNothing);
  });

  testWidgets('搜索无结果时给出明确空态', (tester) async {
    await tester.pumpWidget(wrap(const LogTab(log: sampleLog, issues: issues)));
    await tester.pumpAndSettle();

    await tester.enterText(
      find.byKey(const Key('log_search')),
      'zzz-不存在的关键词',
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('没有匹配的日志'), findsOneWidget);
    expect(find.textContaining('没有匹配的提示'), findsOneWidget);
  });

  testWidgets('空日志不报错且复制按钮禁用', (tester) async {
    await tester.pumpWidget(wrap(const LogTab(log: '', issues: [])));
    await tester.pumpAndSettle();
    expect(find.textContaining('暂无提示'), findsOneWidget);
    final copy = find.byKey(const Key('log_copy'));
    expect(tester.widget<IconButton>(copy).onPressed, isNull);
  });

  testWidgets('日志按成功/失败/警告分色，失败不再与警告同色', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: buildMcTheme(Brightness.dark),
        home: const Scaffold(
          body: SingleChildScrollView(
            child: McLogLines(
              '[10:00:01] ✓ 翻译完成 12 条\n'
              '[10:00:02] ⚠ 网络超时：重试中\n'
              '[10:00:03] 失败：占位符校验未通过',
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final c = McColors.forAccent(Brightness.dark, McAccent.grass);
    Color textColor(String part) => tester
        .widget<Text>(find.textContaining(part).first)
        .style!
        .color!;

    expect(textColor('翻译完成'), c.grass);
    expect(textColor('失败：占位符'), c.red);
    expect(textColor('网络超时'), c.gold);
  });
}
