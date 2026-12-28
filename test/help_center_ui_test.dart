/// 帮助中心（效果图 34）：左分类、右 FAQ、搜索与底部动作。
library;

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/help_center.dart';

void main() {
  testWidgets('帮助中心按分类展示、可搜索并跳转条目', (tester) async {
    final nav = <int>[];
    await tester.binding.setSurfaceSize(const Size(1280, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: HelpCenter(onNavigate: nav.add),
        ),
      ),
    );
    await tester.pump();

    expect(find.text('帮助中心'), findsOneWidget);
    expect(find.textContaining('条指南 · 离线可用'), findsOneWidget);
    expect(find.text('打开首次使用引导'), findsOneWidget);
    expect(find.text('查看完整更新日志'), findsOneWidget);
    expect(find.text('复制诊断信息用于反馈'), findsOneWidget);
    // 默认展示第一分类“快速上手”。
    expect(find.text('快速上手：推荐工作流'), findsOneWidget);

    await tester.tap(find.byKey(const Key('help_nav_quickstart')));
    expect(nav, [7]);

    await tester.tap(find.byKey(const Key('help_cat_faq')));
    await tester.pump();
    expect(find.text('API Key 存在哪里？会随配置备份泄露吗？'), findsOneWidget);

    await tester.enterText(find.byType(TextField), '快捷键');
    await tester.pump();
    expect(find.text('键盘快捷键'), findsOneWidget);
    expect(tester.takeException(), isNull);

    // 查看完整更新日志弹出对话框。
    await tester.tap(find.byKey(const Key('help_changelog')));
    await tester.pumpAndSettle();
    expect(find.text('更新日志'), findsOneWidget);
    await tester.tap(find.text('关闭'));
    await tester.pumpAndSettle();
    expect(find.text('更新日志'), findsNothing);
  });
}