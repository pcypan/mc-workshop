/// CurseForge API Key 锁定态 + 编辑警告 + 确认/重置默认流程。
/// 关键回归：该区块已从翻译服务页移到“路径与存储”，与翻译后端无关。
library;

import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/app_config.dart';
import 'package:mc_localizer_flutter/core/backend_factory.dart';
import 'package:mc_localizer_flutter/core/modpack_resources.dart'
    show kCommunityCfApiKey;
import 'package:mc_localizer_flutter/settings_tab.dart';

void main() {
  late Directory tmp;
  late AppConfig cfg;
  final logs = <String>[];

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('cf_api_key_lock_ui');
    cfg = AppConfig(dataDir: tmp.path);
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
            initialSection: SettingsSection.downloads,
          ),
        ),
      ),
    ));
    await tester.pump();
    for (var i = 0; i < 40; i++) {
      if (find.byKey(const Key('settings_cf_key_reset')).evaluate().isNotEmpty) {
        break;
      }
      await tester.drag(find.byType(ListView).first, const Offset(0, -400));
      await tester.pump();
    }
    // 区块已移到“路径与存储”底部：构建出来不代表在视口内，需要真正滚进视口。
    await tester.ensureVisible(
      find.byKey(const Key('settings_cf_key_edit')),
    );
    await tester.pumpAndSettle();
  }

  TextField cfField(WidgetTester tester) =>
      tester.widget<TextField>(find.byKey(const Key('settings_cf_api_key')));

  OutlinedButton cfButton(WidgetTester tester, String key) =>
      tester.widget<OutlinedButton>(find.byKey(Key(key)));

  String persistedCfKey() {
    final data = jsonDecode(
      File(cfg.configPath).readAsStringSync(),
    ) as Map<String, dynamic>;
    return data['curseforgeApiKey'] as String;
  }

  Future<void> unlock(WidgetTester tester) async {
    await tester.tap(find.byKey(const Key('settings_cf_key_edit')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('继续编辑'));
    await tester.pumpAndSettle();
  }

  testWidgets('CF Key 位于路径与存储分类，且不受翻译后端影响', (tester) async {
    addTearDown(() => tester.binding.setSurfaceSize(null));
    cfg.backend = BackendKind.freeOnline;
    await pumpSettings(tester);

    expect(find.byKey(const Key('settings_cf_api_key')), findsOneWidget,
        reason: '免费聚合后端下也必须能看到 CF Key');
    expect(find.byKey(const Key('settings_cf_key_edit')), findsOneWidget);
    expect(find.byKey(const Key('settings_cf_key_confirm')), findsOneWidget);
    expect(find.byKey(const Key('settings_cf_key_reset')), findsOneWidget);
  });

  testWidgets('默认展示公开 Key 且锁定，确认按钮禁用', (tester) async {
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await pumpSettings(tester);

    expect(cfField(tester).controller!.text, kCommunityCfApiKey);
    expect(cfField(tester).enabled, isFalse, reason: '默认应为锁定态');
    expect(cfButton(tester, 'settings_cf_key_edit').onPressed, isNotNull);
    expect(cfButton(tester, 'settings_cf_key_confirm').onPressed, isNull,
        reason: '未解锁时确认按钮应禁用');
    expect(cfButton(tester, 'settings_cf_key_reset').onPressed, isNotNull);
  });

  testWidgets('点编辑弹出警告，取消不解锁，确认后解锁', (tester) async {
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await pumpSettings(tester);

    await tester.tap(find.byKey(const Key('settings_cf_key_edit')));
    await tester.pumpAndSettle();

    expect(find.text('编辑 CurseForge API Key'), findsOneWidget);
    expect(find.textContaining('公开 Key'), findsWidgets);

    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(cfField(tester).enabled, isFalse, reason: '取消后仍应锁定');

    await unlock(tester);
    expect(cfField(tester).enabled, isTrue);
    expect(cfButton(tester, 'settings_cf_key_confirm').onPressed, isNotNull);
    expect(cfButton(tester, 'settings_cf_key_edit').onPressed, isNull,
        reason: '已解锁时编辑按钮应禁用');
  });

  testWidgets('草稿未确认不写盘，确认后落盘并重锁，重置默认回落公开 Key', (tester) async {
    addTearDown(() => tester.binding.setSurfaceSize(null));
    cfg.curseforgeApiKey = 'CUSTOM_OLD';
    cfg.saveConfig();
    await pumpSettings(tester);

    await unlock(tester);
    await tester.enterText(
        find.byKey(const Key('settings_cf_api_key')), 'MY_NEW_KEY');
    await tester.pump(const Duration(milliseconds: 400));
    expect(cfg.curseforgeApiKey, 'CUSTOM_OLD',
        reason: '未点确认的草稿不得进入配置');
    expect(persistedCfKey(), 'CUSTOM_OLD');

    await tester.tap(find.byKey(const Key('settings_cf_key_confirm')));
    await tester.pumpAndSettle();
    expect(cfg.curseforgeApiKey, 'MY_NEW_KEY');
    expect(persistedCfKey(), 'MY_NEW_KEY');
    expect(cfField(tester).enabled, isFalse, reason: '确认后应重新锁定');
    expect(logs, contains('CurseForge API Key 已保存'));

    await tester.tap(find.byKey(const Key('settings_cf_key_reset')));
    await tester.pumpAndSettle();
    expect(cfg.curseforgeApiKey, '');
    expect(persistedCfKey(), '');
    expect(cfField(tester).controller!.text, kCommunityCfApiKey);
    expect(cfField(tester).enabled, isFalse);
  });

  testWidgets('填入公开 Key 等同于恢复默认', (tester) async {
    addTearDown(() => tester.binding.setSurfaceSize(null));
    cfg.curseforgeApiKey = 'CUSTOM_OLD';
    cfg.saveConfig();
    await pumpSettings(tester);

    await unlock(tester);
    await tester.enterText(find.byKey(const Key('settings_cf_api_key')),
        kCommunityCfApiKey);
    await tester.tap(find.byKey(const Key('settings_cf_key_confirm')));
    await tester.pumpAndSettle();

    expect(cfg.curseforgeApiKey, '', reason: '公开 Key 应规范化为空串');
    expect(persistedCfKey(), '');
    expect(cfField(tester).controller!.text, kCommunityCfApiKey);
  });
}
