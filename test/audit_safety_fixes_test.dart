// 本轮审计修复的回归测试：还原安全顺序、批量撤销失败可见、任务看门狗、
// 崩溃兜底无条件安装、翻译记忆存盘失败可见。
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/diagnostics/crash_logger.dart';
import 'package:mc_localizer_flutter/core/jar_utils.dart';
import 'package:mc_localizer_flutter/core/task_registry.dart';
import 'package:mc_localizer_flutter/core/translation_memory.dart';

void main() {
  late Directory tmp;
  String p(String name) => '${tmp.path}${Platform.pathSeparator}$name';

  setUp(() => tmp = Directory.systemTemp.createTempSync('audit_safety_test'));
  tearDown(() {
    try {
      tmp.deleteSync(recursive: true);
    } catch (_) {}
  });

  group('还原与批量撤销', () {
    test('还原成功：备份被移回原名，原汉化版暂存文件被清理', () {
      final jar = p('demo.jar');
      File(jar).writeAsBytesSync([1, 2, 3]);
      File('$jar.disabled').writeAsBytesSync([9, 9]);

      final (ok, msg) = restoreBackup(jar);

      expect(ok, isTrue, reason: msg);
      expect(File(jar).readAsBytesSync(), [9, 9]);
      expect(File('$jar.disabled').existsSync(), isFalse);
      expect(File('$jar.restore_tmp').existsSync(), isFalse);
    });

    test('批量撤销失败不再被空 catch 吞掉', () {
      final jar = p('demo.jar');
      File(jar).writeAsBytesSync([1]);
      final snapshots = {
        jar: UndoRestoreEntry(p('nonexistent/disabled.jar'), [2]),
      };
      final errors = <String>[];

      final ok = undoRestoreBatch(snapshots, errors: errors);

      expect(ok, 0);
      expect(errors, isNotEmpty);
      expect(errors.first, contains('demo.jar'));
      expect(File(jar).readAsBytesSync(), [1]);
    });
  });

  group('任务看门狗', () {
    setUp(() {
      TaskRegistry.instance.clearForTest();
      TaskRegistry.instance.configureWatchdog(stallAfter: null);
    });
    tearDown(() {
      TaskRegistry.instance.configureWatchdog(stallAfter: null);
      TaskRegistry.instance.clearForTest();
    });

    test('陈旧任务只告警一次；进度更新后重置计时', () {
      var now = DateTime(2026, 1, 1, 0, 0);
      final stalled = <String>[];
      TaskRegistry.instance.configureWatchdog(
        stallAfter: const Duration(minutes: 5),
        now: () => now,
        onStalled: (e) => stalled.add(e.id),
      );
      final id = TaskRegistry.instance.register(label: '长任务');
      expect(stalled, isEmpty);

      now = now.add(const Duration(minutes: 6));
      TaskRegistry.instance.checkStalled();
      expect(stalled, [id]);
      TaskRegistry.instance.checkStalled();
      expect(stalled, [id], reason: '同一任务不应重复告警');

      TaskRegistry.instance.updateProgress(id, 0.5);
      now = now.add(const Duration(minutes: 6));
      TaskRegistry.instance.checkStalled();
      expect(stalled, [id, id], reason: '进度更新后允许再次告警');
    });

    test('stalled 列表基于最后进度时间，finish 后不再出现', () {
      var now = DateTime(2026, 1, 1);
      TaskRegistry.instance.configureWatchdog(
        stallAfter: const Duration(minutes: 5),
        now: () => now,
      );
      final id = TaskRegistry.instance.register(label: '任务');
      now = now.add(const Duration(minutes: 6));
      expect(TaskRegistry.instance.stalled.map((e) => e.id), [id]);
      TaskRegistry.instance.finish(id);
      expect(TaskRegistry.instance.stalled, isEmpty);
    });
  });

  group('崩溃兜底', () {
    test('日志目录判不出来时仍安装全局异常处理器', () {
      final prevFlutter = FlutterError.onError;
      final prevPlatform = PlatformDispatcher.instance.onError;
      addTearDown(() {
        FlutterError.onError = prevFlutter;
        PlatformDispatcher.instance.onError = prevPlatform;
        resetCrashLoggerForTest();
      });
      resetCrashLoggerForTest();
      FlutterError.onError = null;
      PlatformDispatcher.instance.onError = null;

      initCrashLogger(dataDir: '');

      expect(FlutterError.onError, isNotNull);
      expect(PlatformDispatcher.instance.onError, isNotNull);
      expect(currentCrashLogPath, isEmpty);
    });
  });

  group('翻译记忆存盘', () {
    test('保存失败触发回调、记录原因，但内存条目不丢', () {
      final errors = <String>[];
      final mem = TranslationMemory(onSaveError: errors.add)
        ..remember('Diamond', '钻石');
      final blocker = p('blocker');
      File(blocker).writeAsBytesSync([1]);

      final ok = mem.save('$blocker${Platform.pathSeparator}tm.json');

      expect(ok, isFalse);
      expect(errors, isNotEmpty);
      expect(mem.lastSaveError, isNotNull);
      expect(mem.exact('Diamond'), '钻石');
    });

    test('成功保存清空上次错误', () {
      final mem = TranslationMemory()..remember('Stone', '石头');
      mem.save(p('tm.json'));
      expect(mem.lastSaveError, isNull);
      expect(File(p('tm.json')).existsSync(), isTrue);
    });
  });
}
