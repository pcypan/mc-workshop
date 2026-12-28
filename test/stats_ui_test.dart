/// 统计页（效果图 29）：工具页头、五项指标、趋势卡与最近记录表。
library;

import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/app_config.dart';
import 'package:mc_localizer_flutter/core/stats/stats.dart';
import 'package:mc_localizer_flutter/stats_tab.dart';

void main() {
  testWidgets('统计页渲染指标条、近 14 天趋势和最近记录', (tester) async {
    final tmp = Directory.systemTemp.createTempSync('stats_ui');
    addTearDown(() {
      try {
        tmp.deleteSync(recursive: true);
      } catch (_) {}
    });
    final store = StatsStore('${tmp.path}${Platform.pathSeparator}stats.json');
    store.record(
      StatsEntry(
        time: DateTime.now(),
        mods: 1,
        keys: 1180,
        translated: 1026,
        glossaryHit: 220,
        durationMs: 63000,
        source: 'single',
        detail: 'create-1.20.1.jar',
      ),
    );
    store.record(
      StatsEntry(
        time: DateTime.now().subtract(const Duration(days: 2)),
        mods: 286,
        keys: 2184,
        translated: 1960,
        glossaryHit: 310,
        durationMs: 420000,
        source: 'modpack',
        detail: 'DeceasedCraft',
      ),
    );

    await tester.binding.setSurfaceSize(const Size(1400, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final cfg = AppConfig(dataDir: tmp.path);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: SizedBox.expand(child: StatsTab(cfg: cfg))),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('工具'), findsOneWidget);
    expect(find.text('近 14 天趋势'), findsOneWidget);
    expect(find.text('最近记录'), findsOneWidget);
    expect(find.text('累计汉化'), findsOneWidget);
    expect(find.text('累计模组'), findsOneWidget);
    expect(find.text('累计词条'), findsOneWidget);
    expect(find.text('实际新译'), findsOneWidget);
    expect(find.text('今日次数'), findsOneWidget);
    expect(find.text('单文件 · create-1.20.1.jar'), findsOneWidget);
    expect(find.text('整合包 · DeceasedCraft'), findsOneWidget);
    expect(find.text('已生成结果'), findsNWidgets(2));
    expect(tester.takeException(), isNull);
  });

  testWidgets('统计页空态展示提示而不是整屏空白', (tester) async {
    final tmp = Directory.systemTemp.createTempSync('stats_ui_empty');
    addTearDown(() {
      try {
        tmp.deleteSync(recursive: true);
      } catch (_) {}
    });
    await tester.binding.setSurfaceSize(const Size(1400, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final cfg = AppConfig(dataDir: tmp.path);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: SizedBox.expand(child: StatsTab(cfg: cfg))),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('暂无统计记录'), findsOneWidget);
    expect(find.text('近 14 天趋势'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}