// 失败与诊断页 UI 回归：条目可见、清空后徽标回调、日志面板展示。
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:mc_localizer_flutter/core/diagnostics/translate_diagnostics.dart';
import 'package:mc_localizer_flutter/failure_queue_tab.dart';
import 'package:mc_localizer_flutter/main.dart' show AppConfig;

Future<void> _pump(WidgetTester tester, Widget child) async {
  await tester.binding.setSurfaceSize(const Size(1100, 760));
  await tester.pumpWidget(
    MaterialApp(
      theme: ThemeData(brightness: Brightness.dark),
      home: Scaffold(body: child),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('失败条目与诊断日志可见，清空后回调更新徽标', (tester) async {
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final tmp = Directory.systemTemp.createTempSync('mc_fail_ui_');
    addTearDown(() {
      if (tmp.existsSync()) tmp.deleteSync(recursive: true);
    });
    final queue =
        FailureQueue('${tmp.path}${Platform.pathSeparator}failed.json')
          ..enqueueSimple(
            key: 'block.test',
            source: 'Test',
            reason: '保留原文',
            kind: TranslateFailureKind.placeholder,
          );
    TranslationLogSink(
      '${tmp.path}${Platform.pathSeparator}translate_log.jsonl',
    ).append('warn', '测试警告');
    var changed = 0;

    await _pump(
      tester,
      FailureQueueTab(
        cfg: AppConfig(dataDir: tmp.path),
        failureQueue: queue,
        onLog: (_) {},
        onWarn: (_) {},
        onFailuresChanged: () => changed++,
      ),
    );

    expect(find.text('工具'), findsOneWidget);
    expect(find.text('失败队列'), findsOneWidget);
    expect(find.text('block.test'), findsOneWidget);
    expect(find.textContaining('测试警告'), findsOneWidget);
    expect(find.byKey(const Key('failure_retry')), findsOneWidget);

    await tester.tap(find.text('清空'));
    await tester.pumpAndSettle();
    expect(queue.unresolvedCount, 0);
    expect(changed, greaterThan(0));
  });
}
