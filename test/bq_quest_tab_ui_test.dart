// 任务书汉化页 UI 回归：页头/说明可见，未选文件时两个动作按钮都禁用。
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:mc_localizer_flutter/bq_quest_tab.dart';
import 'package:mc_localizer_flutter/core/app_config.dart';

void main() {
  testWidgets('未选任务书时不可翻译也不可还原', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1000, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final cfg = AppConfig(dataDir: '.');
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: BqQuestTab(cfg: cfg, onLog: (_) {}, onWarn: (_) {}),
      ),
    ));
    await tester.pumpAndSettle();

    expect(find.text('任务书汉化'), findsWidgets);
    expect(find.textContaining('DefaultQuests.json'), findsWidgets);
    expect(find.text('未选择'), findsOneWidget);
    expect(find.byIcon(Icons.upload_file), findsOneWidget);

    final translate = find.widgetWithText(FilledButton, '翻译并写回（0 条）');
    expect(translate, findsOneWidget);
    expect(tester.widget<FilledButton>(translate).onPressed, isNull);

    final restore = find.widgetWithText(OutlinedButton, '还原原版');
    expect(restore, findsOneWidget);
    expect(tester.widget<OutlinedButton>(restore).onPressed, isNull);
  });
}
