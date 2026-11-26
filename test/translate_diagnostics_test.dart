// 翻译诊断存储层测试：失败队列去重/落盘、结构化日志、任务进度快照。
import 'dart:io';

import 'package:test/test.dart';

import 'package:mc_localizer_flutter/core/task_registry.dart';
import 'package:mc_localizer_flutter/core/diagnostics/translate_diagnostics.dart';

Directory _tempDir() => Directory.systemTemp.createTempSync('mc_diag_test_');

void main() {
  late Directory dir;
  setUp(() => dir = _tempDir());
  tearDown(() {
    // 确保任务注册表不把临时目录留在钩子后面。
    TaskRegistry.instance.configureProgressPersistence(null);
    TaskRegistry.instance.clearForTest();
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });

  test('失败队列去重、落盘、重载、解决与清空', () {
    final path = '${dir.path}${Platform.pathSeparator}failed.json';
    final queue = FailureQueue(path)
      ..enqueueSimple(
        key: 'item.test',
        source: 'Test',
        reason: '缺少译文',
        kind: TranslateFailureKind.missingKey,
        jarPath: r'C:\mc\mods\a.jar',
      );
    // 同 key + 同因 + 同 jar 只保留一条，次数递增。
    queue.enqueueSimple(
      key: 'item.test',
      source: 'Test',
      reason: '缺少译文',
      kind: TranslateFailureKind.missingKey,
      jarPath: r'C:\mc\mods\a.jar',
    );
    expect(queue.unresolvedCount, 1);
    expect(queue.unresolved.first.retryCount, 2);
    expect(queue.unresolved.first.displayKey, contains('a.jar'));

    final reloaded = FailureQueue(path);
    expect(reloaded.unresolvedCount, 1);
    expect(reloaded.unresolved.first.kind, TranslateFailureKind.missingKey);

    expect(reloaded.resolveWhere((e) => e.key == 'item.test'), 1);
    expect(reloaded.unresolvedCount, 0);
    expect(FailureQueue(path).all.single.resolved, isTrue);
    reloaded
      ..enqueueSimple(key: 'x', source: 'X', reason: 'boom')
      ..clear();
    expect(FailureQueue(path).all, isEmpty);
  });

  test('结构化日志追加并可读最近行', () {
    final path = '${dir.path}${Platform.pathSeparator}log.jsonl';
    final sink = TranslationLogSink(path)
      ..append('warn', '批次调用失败：500')
      ..append('info', '翻译完成');
    final lines = sink.recent(limit: 10);
    expect(lines.length, 2);
    expect(lines.first, contains('WARN'));
    expect(lines.first, contains('批次调用失败'));
    expect(lines.last, contains('翻译完成'));
    expect(TranslationLogSink(path).recent().length, 2);
  });

  test('任务进度快照落盘、重载与上限裁剪', () {
    final path = '${dir.path}${Platform.pathSeparator}progress.json';
    final store = TaskProgressStore(path);
    for (var i = 0; i < 15; i++) {
      store.upsert(
        id: 'task_$i',
        label: '任务 $i',
        progress: i / 15,
        status: 'done',
      );
    }
    final reloaded = TaskProgressStore(path);
    expect(reloaded.snapshots().length, TaskProgressStore.maxEntries);
    expect(reloaded.snapshots().first.label, '任务 14');

    // TaskRegistry 注入后可自动写快照。
    TaskRegistry.instance.clearForTest();
    TaskRegistry.instance.configureProgressPersistence(reloaded);
    final id = TaskRegistry.instance.register(label: '进度测试');
    TaskRegistry.instance.updateProgress(id, 0.5);
    TaskRegistry.instance.finish(id, status: TaskStatus.error);
    final persisted = TaskProgressStore(path)
        .snapshots()
        .firstWhere((e) => e.id == id);
    expect(persisted.progress, 0.5);
    expect(persisted.status, 'error');
  });

  test('未知 kind 降级为 general，格式化文本可复制', () {
    final e = FailureEntry.fromJson({
      'key': 'k',
      'source': 'Hello',
      'reason': 'x',
      'kind': 'future-kind',
      'time': DateTime.now().toIso8601String(),
    });
    expect(e.kind, TranslateFailureKind.general);
    expect(failureKindFromName('pack'), TranslateFailureKind.pack);
  });
}
