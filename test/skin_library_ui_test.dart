// 效果图 11 回归：皮肤库新版页头、皮肤库面板与宽/窄屏渲染不溢出。
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:mc_localizer_flutter/main.dart' show AppConfig;
import 'package:mc_localizer_flutter/skin_tab.dart';

void main() {
  testWidgets('皮肤库宽屏渲染核心区块并可切换筛选', (tester) async {
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final tmp = Directory.systemTemp.createTempSync('mc_skin_ui_');
    addTearDown(() {
      if (tmp.existsSync()) tmp.deleteSync(recursive: true);
    });
    await tester.binding.setSurfaceSize(const Size(1400, 900));
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(brightness: Brightness.light),
        home: SkinTab(
          cfg: AppConfig(dataDir: tmp.path),
          onLog: (_) {},
          onWarn: (_) {},
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 300));
    expect(tester.takeException(), isNull);
    expect(find.text('角色与皮肤'), findsOneWidget);
    expect(find.text('皮肤库'), findsWidgets);
    expect(find.text('当前角色'), findsOneWidget);
    expect(find.text('内置'), findsOneWidget);
    expect(find.text('含披风'), findsOneWidget);
    expect(find.text('导入 PNG'), findsOneWidget);
    expect(find.text('批量导入'), findsOneWidget);

    await tester.tap(find.text('内置'));
    await tester.pump(const Duration(milliseconds: 200));
    expect(tester.takeException(), isNull);
    expect(find.text('批量导入'), findsOneWidget);
  });

  testWidgets('皮肤库窄屏可滚动不溢出', (tester) async {
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final tmp = Directory.systemTemp.createTempSync('mc_skin_narrow_');
    addTearDown(() {
      if (tmp.existsSync()) tmp.deleteSync(recursive: true);
    });
    await tester.binding.setSurfaceSize(const Size(760, 620));
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(brightness: Brightness.light),
        home: SkinTab(
          cfg: AppConfig(dataDir: tmp.path),
          onLog: (_) {},
          onWarn: (_) {},
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 300));
    expect(tester.takeException(), isNull);
    expect(find.text('角色与皮肤'), findsOneWidget);
    expect(find.text('导入 PNG'), findsOneWidget);
  });
}