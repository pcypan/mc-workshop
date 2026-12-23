// 交互优化回归：硬编码 / FTB / Patchouli 的「一键扫描并写回」入口存在。
// 纯渲染冒烟，不触发真实扫描或翻译。
library;

import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/app_config.dart';
import 'package:mc_localizer_flutter/ftb_quests_tab.dart';
import 'package:mc_localizer_flutter/hardcoded_tab.dart';
import 'package:mc_localizer_flutter/patchouli_tab.dart';

Widget _wrap(Widget child) => MaterialApp(
      theme: ThemeData(brightness: Brightness.dark),
      home: Scaffold(body: SizedBox.expand(child: child)),
    );

void main() {
  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('quick_actions_ui'));
  tearDown(() {
    try {
      tmp.deleteSync(recursive: true);
    } catch (_) {}
  });

  AppConfig cfg() => AppConfig(dataDir: tmp.path);
  void noop(String _) {}

  testWidgets('硬编码页有一键扫描并写回按钮', (tester) async {
    await tester.pumpWidget(_wrap(HardcodedTab(
      cfg: cfg(),
      onLog: noop,
      onWarn: noop,
    )));
    await tester.pumpAndSettle();
    expect(find.text('一键扫描并写回'), findsOneWidget);
    expect(find.text('扫描硬编码英文'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('FTB 任务页有一键扫描并写回按钮', (tester) async {
    await tester.pumpWidget(_wrap(FtbQuestsTab(
      cfg: cfg(),
      onLog: noop,
      onWarn: noop,
    )));
    await tester.pumpAndSettle();
    expect(find.text('一键扫描并写回'), findsOneWidget);
    expect(find.text('扫描'), findsWidgets);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Patchouli 页有一键扫描并写回按钮', (tester) async {
    await tester.pumpWidget(_wrap(PatchouliTab(
      cfg: cfg(),
      onLog: noop,
      onWarn: noop,
    )));
    await tester.pumpAndSettle();
    expect(find.text('一键扫描并写回'), findsOneWidget);
    expect(find.text('扫描'), findsWidgets);
    expect(tester.takeException(), isNull);
  });
}
