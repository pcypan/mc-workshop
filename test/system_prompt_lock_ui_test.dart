/// 系统提示词锁定态 + 编辑警告 + 保存/恢复默认流程。
library;

import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/app_config.dart';
import 'package:mc_localizer_flutter/core/backend_factory.dart';
import 'package:mc_localizer_flutter/core/engines.dart';
import 'package:mc_localizer_flutter/settings_tab.dart';

void main() {
  late Directory tmp;
  late AppConfig cfg;
  final logs = <String>[];

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('system_prompt_lock_ui');
    cfg = AppConfig(dataDir: tmp.path);
    // 系统提示词区块只在 OpenAI 兼容后端下渲染。
    cfg.backend = BackendKind.openai;
    logs.clear();
  });

  tearDown(() {
    try {
      tmp.deleteSync(recursive: true);
    } catch (_) {}
  });

  Future<void> pumpSettings(WidgetTester tester) async {
    await tester.binding.setSurfaceSize(const Size(1280, 900));
    await tester.pumpWidget(MaterialApp(
      theme: ThemeData(brightness: Brightness.dark),
      home: Scaffold(
        body: SizedBox.expand(
          child: SettingsTab(
            cfg: cfg,
            onLog: logs.add,
            initialSection: SettingsSection.translation,
          ),
        ),
      ),
    ));
    await tester.pump();
    // 高级设置默认折叠：先展开，再滚动到系统提示词区块。
    final toggle = find.byKey(const Key('settings_translation_advanced_toggle'));
    for (var i = 0; i < 20 && toggle.evaluate().isEmpty; i++) {
      await tester.drag(find.byType(ListView).first, const Offset(0, -240));
      await tester.pumpAndSettle();
    }
    await tester.ensureVisible(toggle);
    await tester.pumpAndSettle();
    await tester.tap(toggle);
    await tester.pumpAndSettle();
    // 系统提示词在展开区上方，滚动直到输入框进入视口。
    for (var i = 0; i < 40; i++) {
      // 以按钮为终点：输入框之上还有状态文案，输入框可见时按钮仍在视口下方。
      if (find.byKey(const Key('settings_prompt_edit')).evaluate().isNotEmpty) {
        break;
      }
      await tester.drag(find.byType(ListView).first, const Offset(0, -400));
      await tester.pump();
    }
    await tester.ensureVisible(find.byKey(const Key('settings_prompt_edit')));
    await tester.pumpAndSettle();
  }

  TextField promptField(WidgetTester tester) =>
      tester.widget<TextField>(find.byKey(const Key('settings_prompt_field')));

  OutlinedButton promptButton(WidgetTester tester, String key) =>
      tester.widget<OutlinedButton>(find.byKey(Key(key)));

  String persistedPrompt() {
    final data = jsonDecode(
      File(cfg.configPath).readAsStringSync(),
    ) as Map<String, dynamic>;
    return data['systemPrompt'] as String;
  }

  Future<void> unlock(WidgetTester tester) async {
    await tester.tap(find.byKey(const Key('settings_prompt_edit')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('我已知晓，继续编辑'));
    await tester.pumpAndSettle();
  }

  testWidgets('系统提示词默认锁定，编辑/保存/恢复默认三按钮齐备', (tester) async {
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await pumpSettings(tester);

    expect(promptField(tester).enabled, isFalse, reason: '默认应为锁定态');
    expect(find.byKey(const Key('settings_prompt_edit')), findsOneWidget);
    expect(find.byKey(const Key('settings_prompt_save')), findsOneWidget);
    expect(find.byKey(const Key('settings_prompt_reset')), findsOneWidget);
    expect(promptButton(tester, 'settings_prompt_edit').onPressed, isNotNull);
    expect(promptButton(tester, 'settings_prompt_save').onPressed, isNull,
        reason: '未解锁时保存按钮应禁用');
    expect(promptButton(tester, 'settings_prompt_reset').onPressed, isNotNull);
  });

  testWidgets('点编辑弹出警告，取消不解锁，确认后解锁', (tester) async {
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await pumpSettings(tester);

    await tester.tap(find.byKey(const Key('settings_prompt_edit')));
    await tester.pumpAndSettle();

    expect(find.text('编辑系统提示词'), findsOneWidget);
    expect(find.textContaining('占位符'), findsWidgets,
        reason: '警告应说明破坏占位符的风险');

    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(promptField(tester).enabled, isFalse, reason: '取消后仍应锁定');

    await unlock(tester);
    expect(promptField(tester).enabled, isTrue);
    expect(promptButton(tester, 'settings_prompt_save').onPressed, isNotNull);
    expect(promptButton(tester, 'settings_prompt_edit').onPressed, isNull,
        reason: '已解锁时编辑按钮应禁用');
  });

  testWidgets('草稿未保存不写盘，保存后落盘并重新锁定，恢复默认写回内置提示词', (tester) async {
    addTearDown(() => tester.binding.setSurfaceSize(null));
    cfg.engine.systemPrompt = 'ORIGINAL PROMPT';
    cfg.saveConfig();
    await pumpSettings(tester);

    await unlock(tester);
    await tester.enterText(find.byKey(const Key('settings_prompt_field')), 'DRAFT PROMPT');
    await tester.pump(const Duration(milliseconds: 400));
    expect(cfg.engine.systemPrompt, 'ORIGINAL PROMPT',
        reason: '未点保存的草稿不得进入配置');
    expect(persistedPrompt(), 'ORIGINAL PROMPT');

    await tester.tap(find.byKey(const Key('settings_prompt_save')));
    await tester.pumpAndSettle();
    expect(cfg.engine.systemPrompt, 'DRAFT PROMPT');
    expect(persistedPrompt(), 'DRAFT PROMPT');
    expect(promptField(tester).enabled, isFalse, reason: '保存后应重新锁定');
    expect(logs, contains('系统提示词已保存'));

    await tester.tap(find.byKey(const Key('settings_prompt_reset')));
    await tester.pumpAndSettle();
    expect(cfg.engine.systemPrompt, defaultSystemPrompt);
    expect(persistedPrompt(), defaultSystemPrompt);
    expect(promptField(tester).controller!.text, defaultSystemPrompt);
    expect(promptField(tester).enabled, isFalse);
  });
}
