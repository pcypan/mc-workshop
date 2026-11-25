/// 可取消的后台任务工具。
///
/// 背景：`Isolate.run` 不返回 Isolate 句柄、也不共享内存，无法中途取消；
/// 而 UI 里「取消」必须真的停下工作（只藏进度条是假取消，比没有更糟）。
/// 这里用 `Isolate.spawn` + `Isolate.kill(immediate)`：后者是唯一能打断
/// 同步紧密循环（ZipDecoder、大 for 循环）的手段，无需 worker 配合。
///
/// 任务中心：每个通过 [startCancellable] 启动的任务会自动登记到
/// [TaskRegistry]，使标题栏任务中心可见、Esc 可全局取消。页面原有的
/// `task.cancel()` / `on IsolateCancelled` 处理完全不变。
library;

import 'dart:async';
import 'dart:isolate';

import 'task_registry.dart';

/// 任务被取消时 Future 以此异常完成，UI 层识别为「已取消」而非「失败」。
class IsolateCancelled implements Exception {
  const IsolateCancelled();

  @override
  String toString() => '已取消';
}

/// worker → 主 isolate 的返回包装。spawn 出的 isolate 与主 isolate 同组，
/// 可直接发送自定义对象（与 Isolate.run 能返回复杂对象同理）。
class IsoResult<T> {
  const IsoResult.value(this.value) : error = null;
  const IsoResult.error(this.error) : value = null;

  final T? value;
  final Object? error;
}

/// 一个可取消的后台任务句柄。
class CancellableTask<T> {
  CancellableTask(this._completer, this._iso, this._port, this._onSettled);

  final Completer<T> _completer;
  final Isolate _iso;
  final ReceivePort _port;
  /// 任务终结时回调（由 startCancellable 注入），写回任务中心。
  final void Function(TaskStatus status) _onSettled;

  bool _cancelled = false;
  bool _settled = false;
  bool get isCancelled => _cancelled;

  Future<T> get future => _completer.future;

  /// 由 startCancellable 在 complete/completeError 前调用，确保只写一次任务中心。
  void _settle(TaskStatus status) {
    if (_settled) return;
    _settled = true;
    _onSettled(status);
  }

  /// 真正终止后台工作（包括同步紧密循环），并以 [IsolateCancelled] 完成。
  void cancel() {
    if (_cancelled || _completer.isCompleted) return;
    _cancelled = true;
    try {
      _iso.kill(priority: Isolate.immediate);
    } catch (_) {
      // 任务可能已自然结束，忽略。
    }
    _port.close();
    _settle(TaskStatus.cancelled);
    if (!_completer.isCompleted) {
      _completer.completeError(const IsolateCancelled());
    }
  }

  /// 任务正常/异常结束后清理端口。调用方在 finally 里调用。
  void dispose() {
    _port.close();
    if (!_completer.isCompleted && !_cancelled) cancel();
  }
}

/// 启动一个可取消的 isolate 任务。
///
/// [entrypoint] 必须是顶层或 static 函数，签名固定为
/// `void Function((SendPort, A))`：从消息里取 [SendPort] 与参数，
/// 完成后 `port.send(IsoResult.value(result))` 或
/// `port.send(IsoResult.error(e.toString()))`。
///
/// [label] 传入后自动登记到全局任务中心；[register] 传 false 关闭登记（测试用）。
Future<CancellableTask<T>> startCancellable<T, A>(
  void Function((SendPort, A)) entrypoint,
  A args, {
  String? label,
  bool register = true,
}) async {
  final port = ReceivePort();
  final completer = Completer<T>();
  final registry = TaskRegistry.instance;
  final taskId = register
      ? registry.register(label: label ?? '后台任务', cancel: null)
      : null;

  // settle 只做一件事：把终态写回任务中心。重复调用由 CancellableTask._settled
  // 与下方的 settled 标志双重保护。
  var settled = false;
  void settle(TaskStatus status) {
    if (settled) return;
    settled = true;
    if (taskId != null) registry.finish(taskId, status: status);
  }

  // 先 spawn 拿到 iso，再构造句柄与挂监听——spawn 是本地同步操作，
  // worker 的执行结果最早也要下一个事件循环才回到 port，不会丢消息。
  late final Isolate iso;
  try {
    iso = await Isolate.spawn(entrypoint, (port.sendPort, args));
  } catch (e) {
    settle(TaskStatus.error);
    port.close();
    rethrow;
  }

  final task = CancellableTask<T>(completer, iso, port, settle);
  if (taskId != null) {
    // 覆盖登记，绑定真实的取消入口。
    registry.register(label: label ?? '后台任务', cancel: task.cancel, id: taskId);
  }

  port.listen(
    (msg) {
      if (completer.isCompleted) return;
      // 用原始类型判断：worker 里 IsoResult.error(...) 的 T 推断为 dynamic，
      // 泛型 is 检查会失败。用 raw type + 手动 cast 才稳。
      if (msg is IsoResult) {
        final error = msg.error;
        if (error != null) {
          task._settle(TaskStatus.error);
          settle(TaskStatus.error);
          completer.completeError(
            error is Exception ? error : StateError(error.toString()),
          );
        } else {
          task._settle(TaskStatus.done);
          settle(TaskStatus.done);
          completer.complete(msg.value as T);
        }
      }
    },
    onDone: () {
      // worker 被 kill 或异常退出但没发结果 → 视为取消。
      if (!completer.isCompleted) {
        task._settle(TaskStatus.cancelled);
        settle(TaskStatus.cancelled);
        completer.completeError(const IsolateCancelled());
      }
    },
  );

  return task;
}
