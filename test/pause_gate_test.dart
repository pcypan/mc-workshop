// 暂停门闸与断点续译的回归测试：
// - PauseGate 的暂停/恢复/取消唤醒语义；
// - runBatchWorkers 的 waitBeforeNext 挂起与恢复；
// - 取消（进度回调抛异常）时，translationsOut 保留已完成批次的结果。
import 'dart:async';

import 'package:test/test.dart';

import 'package:mc_localizer_flutter/core/batch_workers.dart';
import 'package:mc_localizer_flutter/core/pause_gate.dart';

class _Cancel implements Exception {
  const _Cancel();
}

void main() {
  group('PauseGate', () {
    test('初始未暂停，wait 立即返回', () async {
      final g = PauseGate();
      expect(g.isPaused, isFalse);
      await g.wait().timeout(const Duration(milliseconds: 100));
    });

    test('pause 后 wait 挂起，resume 唤醒', () async {
      final g = PauseGate()
        ..pause();
      expect(g.isPaused, isTrue);
      var resumed = false;
      final waiter = g.wait().then((_) => resumed = true);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(resumed, isFalse, reason: '暂停期间不得提前唤醒');
      g.resume();
      await waiter.timeout(const Duration(milliseconds: 100));
      expect(resumed, isTrue);
      expect(g.isPaused, isFalse);
    });

    test('pause/resume 幂等，toggle 切换', () async {
      final g = PauseGate();
      g.pause();
      g.pause(); // 重复 pause 不叠加
      expect(g.isPaused, isTrue);
      g.resume();
      g.resume(); // 重复 resume 安全
      expect(g.isPaused, isFalse);
      g.toggle();
      expect(g.isPaused, isTrue);
      g.toggle();
      expect(g.isPaused, isFalse);
    });

    test('多个等待者都能被同一次 resume 唤醒', () async {
      final g = PauseGate()
        ..pause();
      var count = 0;
      final waiters = [
        g.wait().then((_) => count++),
        g.wait().then((_) => count++),
        g.wait().then((_) => count++),
      ];
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(count, 0);
      g.resume();
      await Future.wait(waiters).timeout(const Duration(milliseconds: 100));
      expect(count, 3);
    });
  });

  group('runBatchWorkers 暂停门闸', () {
    test('未暂停时全部任务顺序完成', () async {
      final done = <int>[];
      await runBatchWorkers<int>(
        [1, 2, 3],
        1,
        (i) async => done.add(i),
        waitBeforeNext: () async {},
      );
      expect(done, [1, 2, 3]);
    });

    test('暂停后停止派发新任务，resume 后接着跑完', () async {
      final gate = PauseGate();
      final done = <int>[];
      final running = runBatchWorkers<int>(
        [1, 2, 3, 4],
        1,
        (i) async {
          done.add(i);
          if (i == 1) gate.pause();
        },
        waitBeforeNext: gate.wait,
      );
      // 第 1 个完成后暂停，后续任务应挂起。
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(done, [1], reason: '暂停后不得继续派发新任务');
      gate.resume();
      await running.timeout(const Duration(milliseconds: 200));
      expect(done, [1, 2, 3, 4]);
    });

    test('暂停中被取消：resume 后进度回调抛异常终止', () async {
      final gate = PauseGate();
      final done = <int>[];
      Object? caught;
      final running = runBatchWorkers<int>(
        [1, 2, 3, 4],
        1,
        (i) async {
          done.add(i);
          if (i == 1) gate.pause();
        },
        onProgress: (d, t) {
          if (done.isNotEmpty && !gate.isPaused && d >= 2) {
            throw const _Cancel();
          }
        },
        waitBeforeNext: gate.wait,
      );
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(done, [1]);
      gate.resume();
      try {
        await running.timeout(const Duration(milliseconds: 200));
      } catch (e) {
        caught = e;
      }
      expect(caught, isA<_Cancel>());
      expect(done.isNotEmpty, isTrue);
      expect(done.length, lessThan(4), reason: '取消后不应跑完全部任务');
    });
  });
}
