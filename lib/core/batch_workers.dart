/// 通用「固定 worker 数消费任务队列」并发执行器（纯 Dart）。
///
/// 与「凑满 N 个 Future 就 Future.wait 等齐」的批次栅栏不同：某个请求慢或
/// 超时时，其余 worker 继续从队列取新任务，整轮不再被最慢的那个拖住。
library;

/// 用 [workers] 个并发 worker 依次消费 [items]，每完成一个任务回调进度。
///
/// 任一任务或进度回调抛异常时停止派发新任务，并在所有在途任务结束后重新
/// 抛出第一个异常 —— UI 层靠进度回调抛出的 `BatchCancelled` 取消整批。
Future<void> runBatchWorkers<T>(
  List<T> items,
  int workers,
  Future<void> Function(T item) action, {
  void Function(int done, int total)? onProgress,

  /// 可选暂停门闸：每个 worker 取下一个任务前 await 一次，暂停时挂起、恢复后继续。
  /// 在途任务不被打断，已完成结果保留。不传则无暂停能力，行为不变。
  Future<void> Function()? waitBeforeNext,
}) async {
  final total = items.length;
  if (total == 0) {
    onProgress?.call(0, 0);
    return;
  }
  final n = workers < 1 ? 1 : (workers > total ? total : workers);
  var next = 0;
  var done = 0;
  var stop = false;
  Object? error;
  StackTrace? stack;

  Future<void> loop() async {
    while (!stop) {
      // 暂停时挂起在取任务之前：暂停前已完成的结果都已落盘，恢复后接着干。
      if (waitBeforeNext != null) await waitBeforeNext();
      if (stop) break;
      final i = next++;
      if (i >= total) break;
      try {
        await action(items[i]);
        done++;
        onProgress?.call(done, total);
      } catch (e, s) {
        // 只保留第一个异常；Dart 单线程事件循环下 next/done 自增无需加锁。
        error ??= e;
        stack ??= s;
        stop = true;
      }
    }
  }

  await Future.wait(
    [for (var w = 0; w < n; w++) loop()],
    eagerError: false,
  );
  if (error != null) {
    Error.throwWithStackTrace(error!, stack ?? StackTrace.current);
  }
}
