import 'package:mc_localizer_flutter/core/retry_unpack.dart';
import 'package:test/test.dart';

void main() {
  test('第 3 次成功：执行 3 次、等待 2 次、间隔递增', () async {
    var calls = 0;
    final waits = <Duration>[];
    final result = await retryUnpack<int>(
      action: (a) async {
        calls++;
        if (a < 3) throw StateError('文件被占用');
        return 42;
      },
      succeeded: (v) => v == 42,
      sleeper: (d) async {
        waits.add(d);
      },
    );
    expect(result, 42);
    expect(calls, 3);
    expect(waits.length, 2);
    expect(waits[0], const Duration(seconds: 2));
    expect(waits[1], const Duration(seconds: 4));
  });

  test('全部失败：抛出最后一次异常', () async {
    var calls = 0;
    Object? thrown;
    try {
      await retryUnpack<int>(
        action: (a) async {
          calls++;
          throw StateError('第 $a 次失败');
        },
        succeeded: (_) => false,
        attempts: 4,
        sleeper: (d) async {},
      );
    } catch (e) {
      thrown = e;
    }
    expect(calls, 4);
    expect(thrown, isA<StateError>());
    expect(thrown.toString(), contains('第 4 次失败'));
  });

  test('action 不抛异常但一直返回失败结果：抛 RetryExhaustedException', () async {
    Object? thrown;
    try {
      await retryUnpack<int>(
        action: (a) async => 0,
        succeeded: (v) => v > 0,
        attempts: 2,
        sleeper: (d) async {},
      );
    } catch (e) {
      thrown = e;
    }
    expect(thrown, isA<RetryExhaustedException>());
    expect(thrown.toString(), contains('2 次'));
  });

  test('第一次就成功：不等待、onRetry 不触发', () async {
    var sleeps = 0;
    var retries = 0;
    final r = await retryUnpack<int>(
      action: (a) async => 7,
      succeeded: (v) => v > 0,
      sleeper: (d) async {
        sleeps++;
      },
      onRetry: (a, e) => retries++,
    );
    expect(r, 7);
    expect(sleeps, 0);
    expect(retries, 0);
  });
}
