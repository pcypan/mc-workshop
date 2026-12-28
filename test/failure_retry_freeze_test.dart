// 回归：免费后端失败后换 API 重试，不应逐条全量重建词库索引导致 UI 冻结。
//
// 复现场景：失败队列里有 N 条可重试词条，词库有上万条；点「重试失败项」后
// 每条成功译文都调用一次 mergeBackGlossary，而后者每次都 buildTermIndex
// 全量重建索引 —— N 次 O(词条总数) 同步跑在 UI isolate 上，窗口灰屏无响应。
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:mc_localizer_flutter/core/backend_factory.dart';
import 'package:mc_localizer_flutter/core/diagnostics/translate_diagnostics.dart';
import 'package:mc_localizer_flutter/failure_queue_tab.dart';
import 'package:mc_localizer_flutter/main.dart' show AppConfig;

/// 记录 mergeBackGlossary 调用次数：修复后无论多少条译文都只应合并一次。
class _CountingConfig extends AppConfig {
  _CountingConfig({required super.dataDir});

  int mergeCalls = 0;

  @override
  int mergeBackGlossary(Map<String, String> learned) {
    mergeCalls++;
    return super.mergeBackGlossary(learned);
  }
}

void main() {
  testWidgets('换 API 后重试失败项：大词库下只批量合并一次且面板恢复', (tester) async {
    final tmp = Directory.systemTemp.createTempSync('mc_retry_freeze_');
    addTearDown(() {
      if (tmp.existsSync()) tmp.deleteSync(recursive: true);
    });

    // 模拟用户在设置页切到付费 API：配置生效后点重试。
    final cfg = _CountingConfig(dataDir: tmp.path)
      ..backend = BackendKind.openai;
    cfg.engine.apiKey = 'fake-key-for-test';
    cfg.engine.baseUrl = 'http://127.0.0.1:1/v1';
    // 模拟内置 CFPA 级别的大词库：逐条重建索引会非常昂贵。
    for (var i = 0; i < 2000; i++) {
      cfg.glossary['base term $i'] = '基础词条 $i';
    }

    final queue = FailureQueue(
      '${tmp.path}${Platform.pathSeparator}failed.json',
    );
    for (var i = 0; i < 12; i++) {
      queue.enqueueSimple(
        key: 'mod$i.key',
        source: 'Source$i',
        reason: '免费额度耗尽',
        kind: TranslateFailureKind.engine,
      );
    }

    await tester.binding.setSurfaceSize(const Size(1100, 760));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(brightness: Brightness.dark),
        home: Scaffold(
          body: FailureQueueTab(
            cfg: cfg,
            failureQueue: queue,
            onLog: (_) {},
            onWarn: (_) {},
            retryBackend: (flat) async =>
                ({for (final k in flat.keys) k: '译-$k'}, <String>[]),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('failure_retry')));
    await tester.pumpAndSettle();

    // 用户确切症状：重试后 UI 应恢复，失败项全部解决，词库只批量写一次。
    expect(find.widgetWithText(OutlinedButton, '重试可重试项'), findsOneWidget);
    expect(queue.unresolvedCount, 0, reason: '成功译文应标记失败项为已解决');
    expect(cfg.glossary['Source0'], '译-Source0');
    expect(cfg.mergeCalls, 1, reason: 'N 条译文只应触发一次全量词库索引重建');
  });
}
