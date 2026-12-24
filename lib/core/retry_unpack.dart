/// 通用「解压重试」执行器，对齐 PCL ExtractModpackFiles 的 5 次重试机制。
///
/// PCL 在解压遇文件占用时按 RetryCount × 2000ms 递增等待后重试，总共尝试 5 次
/// （首次 + 最多 4 次重试，间隔 2/4/6/8 秒递增）。
/// 这里把重试策略与具体解压函数解耦：
///   - [action] 是真正的解压动作（返回 T）；
///   - [succeeded] 判定本次结果是否成功；失败则等待后重试；
///   - [delayFor] 给出第 attempt 次失败后的等待时长（默认 attempt × 2s，PCL 同款）；
///   - [sleeper] 可注入，便于测试时跳过真实等待；
///   - [onRetry] 每次重试前回调，供 UI 显示「第 N 次重试」。
///
/// 全部失败时抛出最后一次的异常；若 [action] 自身不抛异常只是返回失败结果，
/// 则抛 [RetryExhaustedException]。
library;

class RetryExhaustedException implements Exception {
  final int attempts;
  RetryExhaustedException(this.attempts);

  @override
  String toString() => '解包共尝试 $attempts 次后仍失败（最多重试 ${attempts - 1} 次）';
}

Future<T> retryUnpack<T>({
  required Future<T> Function(int attempt) action,
  required bool Function(T result) succeeded,
  int attempts = 5,
  Duration Function(int attempt)? delayFor,
  Future<void> Function(Duration delay)? sleeper,
  void Function(int attempt, Object? error)? onRetry,
}) async {
  final effectiveAttempts = attempts < 1 ? 1 : attempts;
  final wait = delayFor ?? ((a) => Duration(seconds: a * 2));
  final sleep = sleeper ?? Future.delayed;
  Object? lastError;
  for (var a = 1; a <= effectiveAttempts; a++) {
    try {
      final result = await action(a);
      if (succeeded(result)) return result;
      lastError = null;
    } catch (e) {
      lastError = e;
    }
    if (a == effectiveAttempts) break;
    onRetry?.call(a, lastError);
    await sleep(wait(a));
  }
  if (lastError != null) throw lastError;
  throw RetryExhaustedException(effectiveAttempts);
}
