// 服务器插件汉化页 UI 回归：页头/说明可见，未选 jar 时两个动作按钮都禁用。
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:mc_localizer_flutter/core/app_config.dart';
import 'package:mc_localizer_flutter/server_plugin_tab.dart';

void main() {
  testWidgets('未选 jar 时不可翻译也不可还原', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1000, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final cfg = AppConfig(dataDir: '.');
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: ServerPluginTab(cfg: cfg, onLog: (_) {}, onWarn: (_) {}),
      ),
    ));
    await tester.pumpAndSettle();

    expect(find.text('服务器插件汉化'), findsWidgets);
    expect(find.textContaining('plugin.yml'), findsWidgets);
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
