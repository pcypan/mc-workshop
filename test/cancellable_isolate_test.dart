// 可取消 isolate 工具：正常完成 / 异常 / 真取消三条路径。
import 'dart:async';
import 'dart:isolate';

import 'package:mc_localizer_flutter/core/cancellable_isolate.dart';
import 'package:mc_localizer_flutter/core/task_registry.dart';
import 'package:test/test.dart';

void entryEcho((SendPort, int) msg) {
  final (port, n) = msg;
  port.send(IsoResult.value(n * 2));
}

void entryThrow((SendPort, int) msg) {
  final (port, _) = msg;
  port.send(IsoResult.error('boom'));
}

/// 一个不配合取消的同步紧密循环：只有 kill(immediate) 能打断。
void entryBusyLoop((SendPort, int) msg) {
  final (port, _) = msg;
  var x = 0;
  while (true) {
    x++;
    if (x > 0x7fffffff) break;
  }
  port.send(IsoResult.value(x));
}

void main() {
  final registry = TaskRegistry.instance;
  setUp(() => registry.clearForTest());

  test('正常完成返回结果', () async {
    final task = await startCancellable<int, int>(entryEcho, 21);
    expect(await task.future, 42);
    task.dispose();
  });

  test('worker 抛错以 error 完成', () async {
    final task = await startCancellable<int, int>(entryThrow, 0);
    await expectLater(task.future, throwsA(isA<StateError>()));
    task.dispose();
  });

  test('取消能打断同步死循环并以 IsolateCancelled 完成', () async {
    final task = await startCancellable<int, int>(entryBusyLoop, 0);
    // 给 worker 一点时间进入循环，再取消。
    await Future<void>.delayed(const Duration(milliseconds: 50));
    task.cancel();
    await expectLater(task.future, throwsA(isA<IsolateCancelled>()));
  });

  test('重复取消安全', () async {
    final task = await startCancellable<int, int>(entryBusyLoop, 0);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    task.cancel();
    task.cancel();
    await expectLater(task.future, throwsA(isA<IsolateCancelled>()));
  });

  test('任务自动登记到任务中心，完成后写 done', () async {
    final task = await startCancellable<int, int>(entryEcho, 21, label: '回显任务');
    expect(registry.activeCount, 1);
    expect(registry.active.single.label, '回显任务');
    expect(await task.future, 42);
    // port 消息处理完成后状态落定。
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(registry.activeCount, 0);
    expect(registry.history.single.status, TaskStatus.done);
  });

  test('任务中心批量取消会触发 task.cancel', () async {
    final task = await startCancellable<int, int>(entryBusyLoop, 0, label: '死循环');
    expect(registry.activeCount, 1);
    final n = registry.cancelAll();
    expect(n, 1);
    await expectLater(task.future, throwsA(isA<IsolateCancelled>()));
    expect(registry.activeCount, 0);
    expect(registry.history.single.status, TaskStatus.cancelled);
  });

  test('register:false 的任务不进任务中心', () async {
    final task = await startCancellable<int, int>(
      entryEcho,
      5,
      register: false,
    );
    expect(await task.future, 10);
    expect(registry.activeCount, 0);
    expect(registry.history, isEmpty);
  });
}
