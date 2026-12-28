// 工具 · 打包与分发页（效果图 27）：宽窄屏渲染无异常与关键区块存在。
library;

import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/app_config.dart';
import 'package:mc_localizer_flutter/pack_share_tab.dart';

void main() {
  testWidgets('打包与分发页渲染无异常并展示关键区块', (tester) async {
    final tmp = Directory.systemTemp.createTempSync('pack_share_ui_test');
    addTearDown(() => tmp.deleteSync(recursive: true));
    await tester.binding.setSurfaceSize(const Size(1400, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final cfg = AppConfig(dataDir: tmp.path);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox.expand(
            child: PackShareTab(cfg: cfg, onLog: (_) {}, onWarn: (_) {}),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('工具'), findsOneWidget);
    expect(find.text('打包当前实例'), findsOneWidget);
    expect(find.text('标准 mrpack'), findsOneWidget);
    expect(find.text('完整包'), findsOneWidget);
    expect(find.text('导出标准 mrpack'), findsOneWidget);
    expect(find.text('导出完整包'), findsOneWidget);
    expect(find.text('分享与增量更新'), findsOneWidget);
    expect(find.text('对比分享包'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('打包与分发页窄屏可滚动渲染', (tester) async {
    final tmp = Directory.systemTemp.createTempSync(
      'pack_share_ui_test_narrow',
    );
    addTearDown(() => tmp.deleteSync(recursive: true));
    await tester.binding.setSurfaceSize(const Size(760, 620));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final cfg = AppConfig(dataDir: tmp.path);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox.expand(
            child: PackShareTab(cfg: cfg, onLog: (_) {}, onWarn: (_) {}),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });
}
