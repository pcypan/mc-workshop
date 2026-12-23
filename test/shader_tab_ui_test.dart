// 光影包汉化页 UI 回归：页头与说明可见，未选包时翻译按钮禁用。
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:mc_localizer_flutter/core/app_config.dart';
import 'package:mc_localizer_flutter/shader_tab.dart';

void main() {
  testWidgets('光影包页渲染且未选包时不可翻译', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1000, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final cfg = AppConfig(dataDir: '.');
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(body: ShaderTab(cfg: cfg, onLog: (_) {}, onWarn: (_) {})),
    ));
    await tester.pumpAndSettle();

    expect(find.text('光影包汉化'), findsWidgets);
    expect(find.textContaining('GLSL'), findsWidgets);
    expect(find.byIcon(Icons.upload_file), findsOneWidget);
    final translate = find.widgetWithText(FilledButton, '翻译并导出汉化包');
    expect(translate, findsOneWidget);
    expect(tester.widget<FilledButton>(translate).onPressed, isNull);
  });
}
