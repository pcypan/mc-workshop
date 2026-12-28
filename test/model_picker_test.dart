/// 模型下拉选择测试：选中供应商后应给下拉清单，而不是让用户手填模型名。
library;

import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/app_config.dart';
import 'package:mc_localizer_flutter/core/backend_factory.dart';
import 'package:mc_localizer_flutter/settings_tab.dart';

void main() {
  AppConfig cfg(String dir) {
    final c = AppConfig(dataDir: dir);
    c.backend = BackendKind.openai;
    c.saveConfig();
    return c;
  }

  Widget wrap(AppConfig c) => MaterialApp(
    theme: ThemeData(brightness: Brightness.dark),
    home: Scaffold(
      body: SizedBox.expand(
        child: SettingsTab(
          cfg: c,
          onLog: (_) {},
          initialSection: SettingsSection.translation,
        ),
      ),
    ),
  );

  Future<void> scrollTo(WidgetTester tester, Finder finder) async {
    for (var i = 0; i < 60; i++) {
      if (finder.evaluate().isNotEmpty) return;
      await tester.drag(find.byType(ListView).first, const Offset(0, -240));
      await tester.pumpAndSettle();
    }
  }

  testWidgets('选中内置供应商 → 模型是下拉，且默认项可读', (tester) async {
    final tmp = Directory.systemTemp.createTempSync('model_picker');
    addTearDown(() => tmp.deleteSync(recursive: true));
    final c = cfg(tmp.path);
    // 明确落到 DeepSeek，模型用预设默认值。
    c.engine.baseUrl = 'https://api.deepseek.com/v1';
    c.engine.model = 'deepseek-flash';
    c.saveConfig();

    await tester.pumpWidget(wrap(c));
    await tester.pumpAndSettle();

    final picker = find.byKey(const Key('settings_model_choice'));
    await scrollTo(tester, picker);
    await tester.pumpAndSettle();

    expect(picker, findsOneWidget, reason: '应渲染模型下拉框');
    // 手填框此时不该出现（只有切到「自定义」才出）。
    expect(find.byKey(const Key('settings_model_custom')), findsNothing);
    expect(find.text('deepseek-flash'), findsWidgets);
  });

  testWidgets('硅基流动预设的免费模型在下拉里标「免费」', (tester) async {
    final tmp = Directory.systemTemp.createTempSync('model_picker_free');
    addTearDown(() => tmp.deleteSync(recursive: true));
    final c = cfg(tmp.path);
    c.engine.baseUrl = 'https://api.siliconflow.cn/v1';
    c.engine.model = 'Qwen/Qwen2.5-7B-Instruct';
    c.saveConfig();

    await tester.pumpWidget(wrap(c));
    await tester.pumpAndSettle();

    final picker = find.byKey(const Key('settings_model_choice'));
    await scrollTo(tester, picker);
    await tester.pumpAndSettle();

    expect(find.text('Qwen/Qwen2.5-7B-Instruct（免费）'), findsWidgets,
        reason: '内置免费模型必须在 API Key 设置的下拉里直接标出来');
  });

  testWidgets('智谱预设的免费 Flash 模型在下拉里标「免费」', (tester) async {
    final tmp = Directory.systemTemp.createTempSync('model_picker_glm_free');
    addTearDown(() => tmp.deleteSync(recursive: true));
    final c = cfg(tmp.path);
    c.engine.baseUrl = 'https://open.bigmodel.cn/api/paas/v4';
    c.engine.model = 'glm-4.7-flash';
    c.saveConfig();

    await tester.pumpWidget(wrap(c));
    await tester.pumpAndSettle();

    final picker = find.byKey(const Key('settings_model_choice'));
    await scrollTo(tester, picker);
    await tester.pumpAndSettle();

    expect(find.text('glm-4.7-flash（免费）'), findsWidgets,
        reason: '智谱官方免费 Flash 必须在下拉里标出来');
  });

  testWidgets('已存型号不在清单内 → 自动进自定义态，手填框可见且值保留', (tester) async {
    final tmp = Directory.systemTemp.createTempSync('model_picker_custom');
    addTearDown(() => tmp.deleteSync(recursive: true));
    final c = cfg(tmp.path);
    c.engine.baseUrl = 'https://api.openai.com/v1';
    c.engine.model = 'gpt-5-experimental';
    c.saveConfig();

    await tester.pumpWidget(wrap(c));
    await tester.pumpAndSettle();

    final custom = find.byKey(const Key('settings_model_custom'));
    await scrollTo(tester, custom);
    await tester.pumpAndSettle();

    expect(custom, findsOneWidget, reason: '清单外的型号应直接给手填框');
    final tf = tester.widget<TextField>(custom);
    expect(tf.controller!.text, 'gpt-5-experimental', reason: '原值必须保留，不能被覆盖');
  });

  testWidgets('选「自定义（手填）」后出文本框，选中清单项则回收起', (tester) async {
    final tmp = Directory.systemTemp.createTempSync('model_picker_toggle');
    addTearDown(() => tmp.deleteSync(recursive: true));
    final c = cfg(tmp.path);
    c.engine.baseUrl = 'https://api.deepseek.com/v1';
    c.engine.model = 'deepseek-flash';
    c.saveConfig();

    await tester.pumpWidget(wrap(c));
    await tester.pumpAndSettle();

    final picker = find.byKey(const Key('settings_model_choice'));
    await scrollTo(tester, picker);
    await tester.pumpAndSettle();

    // 打开下拉，点「自定义（手填）」。
    await tester.tap(picker);
    await tester.pumpAndSettle();
    await tester.tap(find.text('自定义（手填）').last);
    await tester.pumpAndSettle();

    final custom = find.byKey(const Key('settings_model_custom'));
    expect(custom, findsOneWidget, reason: '切自定义后应出现手填框');

    // 手填一个型号。
    await tester.enterText(custom, 'my-own-model');
    await tester.pump(const Duration(milliseconds: 400));

    // 再切回某个清单项，手填框应收起。
    await tester.ensureVisible(picker);
    await tester.pumpAndSettle();
    await tester.tap(picker);
    await tester.pumpAndSettle();
    await tester.tap(find.text('deepseek-v4-pro').last);
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('settings_model_custom')), findsNothing,
        reason: '选回清单项后手填框应收起');

    // 落盘：模型应变成所选清单项。
    await tester.pump(const Duration(milliseconds: 500));
    final saved = jsonDecode(File(c.configPath).readAsStringSync());
    expect(saved['openaiModel'], 'deepseek-v4-pro');
  });

  testWidgets('切换供应商后模型自动换成该家默认型号', (tester) async {
    final tmp = Directory.systemTemp.createTempSync('model_picker_switch');
    addTearDown(() => tmp.deleteSync(recursive: true));
    final c = cfg(tmp.path);
    c.engine.baseUrl = 'https://api.deepseek.com/v1';
    c.engine.model = 'deepseek-flash';
    c.saveConfig();

    await tester.pumpWidget(wrap(c));
    await tester.pumpAndSettle();

    final presetDrop = find.text('服务商预设（一键填入地址与模型）');
    await scrollTo(tester, presetDrop);
    await tester.pumpAndSettle();

    await tester.tap(find.byType(DropdownButtonFormField<String>).first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('智谱 GLM').last);
    await tester.pumpAndSettle();
    await tester.pump(const Duration(milliseconds: 500));

    final saved = jsonDecode(File(c.configPath).readAsStringSync());
    expect(saved['openaiBase'], 'https://open.bigmodel.cn/api/paas/v4');
    expect(saved['openaiModel'], 'glm-4.7-flash', reason: '切换供应商应填入该家默认模型');
  });
}
