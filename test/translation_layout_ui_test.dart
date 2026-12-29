/// 翻译服务页布局回归：常用项优先、高级项默认折叠、CF Key 不再混在翻译页。
library;

import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/app_config.dart';
import 'package:mc_localizer_flutter/core/backend_factory.dart';
import 'package:mc_localizer_flutter/settings_tab.dart';

void main() {
  late Directory tmp;
  late AppConfig cfg;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('translation_layout_ui');
    cfg = AppConfig(dataDir: tmp.path);
    cfg.backend = BackendKind.openai;
  });

  tearDown(() {
    try {
      tmp.deleteSync(recursive: true);
    } catch (_) {}
  });

  Widget wrap({bool embedded = false, SettingsSection? initialSection}) {
    return MaterialApp(
      theme: ThemeData(brightness: Brightness.light),
      home: Scaffold(
        body: SizedBox.expand(
          child: SettingsTab(
            cfg: cfg,
            onLog: (_) {},
            initialSection: initialSection ?? SettingsSection.translation,
            embeddedInLocalize: embedded,
          ),
        ),
      ),
    );
  }

  Future<void> scrollTo(WidgetTester tester, Finder finder) async {
    for (var i = 0; i < 30 && finder.evaluate().isEmpty; i++) {
      await tester.drag(find.byType(ListView).first, const Offset(0, -260));
      await tester.pumpAndSettle();
    }
    await tester.ensureVisible(finder);
    await tester.pumpAndSettle();
  }

  testWidgets('设置页翻译分类：分组卡片 + 高级设置默认折叠', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1280, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(wrap());
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('translation_connection_card')), findsOneWidget);
    expect(find.byKey(const Key('translation_common_card')), findsOneWidget);
    expect(find.byKey(const Key('settings_use_online_dict')), findsOneWidget);
    // 翻译页不再出现 CurseForge Key。
    expect(find.byKey(const Key('settings_cf_api_key')), findsNothing);
    // 高级项默认隐藏。
    expect(find.byKey(const Key('translation_advanced_body')), findsNothing);
    expect(find.byKey(const Key('autosave_temperature')), findsNothing);

    final skinCard = find.byKey(const Key('translation_skin_card'));
    expect(skinCard, findsNothing);
    expect(find.byKey(const Key('settings_expand_model_choice')), findsNothing);

    final toggle = find.byKey(const Key('settings_translation_advanced_toggle'));
    await scrollTo(tester, toggle);
    await tester.tap(toggle);
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('translation_advanced_body')), findsOneWidget);
    expect(find.byKey(const Key('autosave_temperature')), findsOneWidget);
    expect(find.byKey(const Key('settings_prompt_field')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('汉化区嵌入翻译服务页复用同一套简化布局', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1280, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(wrap(embedded: true));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('translation_connection_card')), findsOneWidget);
    expect(find.byKey(const Key('translation_common_card')), findsOneWidget);
    expect(find.byKey(const Key('settings_translation_advanced_card')), findsOneWidget);
    expect(find.byKey(const Key('translation_skin_card')), findsNothing);
    expect(find.byKey(const Key('settings_cf_api_key')), findsNothing);
    // 目标语言不再只属于 OpenAI 兼容分支。
    expect(find.byKey(const Key('settings_target_language')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('设置页侧栏有独立皮肤模型入口，展示皮肤工坊模型配置', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1280, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(wrap(initialSection: SettingsSection.skin));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('settings_nav_skin')), findsOneWidget);
    expect(find.byKey(const Key('settings_content_skin')), findsOneWidget);
    expect(find.text('皮肤模型'), findsWidgets);
    expect(find.byKey(const Key('skin_model_api_hint')), findsOneWidget);
    expect(find.byKey(const Key('translation_skin_card')), findsOneWidget);
    expect(find.byKey(const Key('settings_expand_model_choice')), findsOneWidget);
    expect(find.byKey(const Key('settings_image_model_provider')), findsOneWidget);
    expect(find.byKey(const Key('translation_connection_card')), findsNothing);
    expect(tester.takeException(), isNull);

    await tester.tap(find.byKey(const Key('skin_model_open_translation')));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const Key('settings_content_translation')),
      findsOneWidget,
    );
  });
}