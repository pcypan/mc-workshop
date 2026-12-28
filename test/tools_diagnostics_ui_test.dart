// 效果图 28 回归：运行与诊断页宽/窄屏可渲染、页签可切换。
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:mc_localizer_flutter/core/diagnostics/translate_diagnostics.dart';
import 'package:mc_localizer_flutter/failure_queue_tab.dart';
import 'package:mc_localizer_flutter/main.dart' show AppConfig;

void main() {
  testWidgets('运行与诊断页宽屏渲染并可切换页签', (tester) async {
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final tmp = Directory.systemTemp.createTempSync('mc_diag_ui_');
    addTearDown(() {
      if (tmp.existsSync()) tmp.deleteSync(recursive: true);
    });
    final queue =
        FailureQueue('${tmp.path}${Platform.pathSeparator}failed.json')
          ..enqueueSimple(
            key: 'item.create.large_cogwheel',
            source: 'Large Cogwheel',
            reason: '翻译结果缺少占位符 %s，已保留英文原文。',
            kind: TranslateFailureKind.placeholder,
          );

    await tester.binding.setSurfaceSize(const Size(1400, 900));
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(brightness: Brightness.light),
        home: Scaffold(
          body: FailureQueueTab(
            cfg: AppConfig(dataDir: tmp.path),
            failureQueue: queue,
            onLog: (_) {},
            onWarn: (_) {},
            logText: '[15:42:08] 已打开诊断工作区\n[15:41:52] 发现 1 条失败翻译',
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('工具'), findsOneWidget);
    expect(find.text('失败队列'), findsOneWidget);
    expect(find.text('诊断概览'), findsOneWidget);
    expect(find.byKey(const Key('diagnostic_bundle_button')), findsOneWidget);
    expect(find.textContaining('翻译失败'), findsWidgets);
    expect(find.text('进度快照'), findsOneWidget);
    expect(find.text('下载失败'), findsWidgets);
    expect(find.text('一键打包诊断包'), findsOneWidget);

    await tester.tap(find.text('进度快照'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('任务进度快照'), findsWidgets);
  });

  testWidgets('运行与诊断页窄屏可滚动不溢出', (tester) async {
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final tmp = Directory.systemTemp.createTempSync('mc_diag_narrow_');
    addTearDown(() {
      if (tmp.existsSync()) tmp.deleteSync(recursive: true);
    });
    await tester.binding.setSurfaceSize(const Size(760, 620));
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(brightness: Brightness.light),
        home: Scaffold(
          body: FailureQueueTab(
            cfg: AppConfig(dataDir: tmp.path),
            onLog: (_) {},
            onWarn: (_) {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('工具'), findsOneWidget);
    expect(find.text('诊断概览'), findsOneWidget);
  });
}


