// 通用 worker 消费队列：慢任务不拖住整轮、进度、异常传播。
import 'package:mc_localizer_flutter/core/batch_workers.dart';
import 'package:test/test.dart';

class _Stop implements Exception {
  const _Stop();
}

void main() {
  test('慢任务不阻塞其余任务（对比批次栅栏）', () async {
    var slowDone = false;
    var finishedBeforeSlow = 0;
    await runBatchWorkers<int>(
      List.generate(6, (i) => i),
      2,
      (i) async {
        await Future<void>.delayed(
          Duration(milliseconds: i == 0 ? 200 : 2),
        );
        if (i == 0) {
          slowDone = true;
        } else if (!slowDone) {
          finishedBeforeSlow++;
        }
      },
    );
    // 栅栏写法里 [2..5] 必须等 [0,1] 那一轮一起结束；worker 池则由
    // 空闲 worker 立刻补位，5 个快任务都应在慢任务完成前跑完。
    expect(finishedBeforeSlow, 5);
  });

  test('workers=1 时严格串行且进度逐次回调', () async {
    final order = <int>[];
    final progress = <int>[];
    await runBatchWorkers<int>(
      [0, 1, 2, 3],
      1,
      (i) async => order.add(i),
      onProgress: (done, total) {
        expect(total, 4);
        progress.add(done);
      },
    );
    expect(order, [0, 1, 2, 3]);
    expect(progress, [1, 2, 3, 4]);
  });

  test('空任务列表仍回调一次 (0,0)，不抛异常', () async {
    var calls = 0;
    await runBatchWorkers<int>(
      <int>[],
      4,
      (_) async {},
      onProgress: (done, total) {
        calls++;
        expect(done, 0);
        expect(total, 0);
      },
    );
    expect(calls, 1);
  });

  test('进度回调抛异常时停止派发并原样重抛（取消信号）', () async {
    var started = 0;
    Object? caught;
    try {
      await runBatchWorkers<int>(
        List.generate(30, (i) => i),
        3,
        (i) async {
          started++;
          await Future<void>.delayed(const Duration(milliseconds: 1));
        },
        onProgress: (done, total) {
          if (done == 2) throw const _Stop();
        },
      );
    } catch (e) {
      caught = e;
    }
    expect(caught, isA<_Stop>());
    expect(started, lessThan(30), reason: '取消后不应继续派发剩余任务');
  });

  test('任务自身抛异常时重抛第一个异常并停止派发', () async {
    var started = 0;
    Object? caught;
    try {
      await runBatchWorkers<int>(
        List.generate(30, (i) => i),
        3,
        (i) async {
          started++;
          if (i == 1) throw const _Stop();
          await Future<void>.delayed(const Duration(milliseconds: 1));
        },
      );
    } catch (e) {
      caught = e;
    }
    expect(caught, isA<_Stop>());
    expect(started, lessThan(30));
  });

  test('workers 大于任务数时不会越界，且全部任务都执行', () async {
    final seen = <int>[];
    await runBatchWorkers<int>([7, 8], 10, (i) async => seen.add(i));
    expect(seen..sort(), [7, 8]);
  });
}
