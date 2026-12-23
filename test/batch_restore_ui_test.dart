// 批量页「一键还原备份」按钮的 UI 回归。
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:mc_localizer_flutter/batch_tab.dart';
import 'package:mc_localizer_flutter/core/app_config.dart';

void main() {
  testWidgets('批量页有一键还原备份按钮，空列表时禁用', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: BatchTab(
            cfg: AppConfig(dataDir: '.'),
            onLog: (_) {},
            onWarn: (_) {},
          ),
        ),
      ),
    );

    final label = find.text('一键还原备份');
    expect(label, findsOneWidget, reason: '工具栏应提供整批还原入口');
    // 新工作流：翻译即就地替换 + 原版 .disabled，手动「一键禁用原版」已删除。
    expect(find.text('一键禁用原版'), findsNothing);

    final btn = tester.widget<OutlinedButton>(
      find.ancestor(of: label, matching: find.byType(OutlinedButton)),
    );
    expect(btn.onPressed, isNull, reason: '没有任何可还原备份时按钮应禁用');

    // 每行单项还原按钮只在「完成」状态出现，空列表不应存在
    expect(find.byTooltip('还原备份'), findsNothing);
  });
}
