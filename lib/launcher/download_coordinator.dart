/// 下载协调器：同一目标路径的下载任务 single-flight，避免并发冲突。
///
/// 场景：资源索引后台刷新与「补全依赖」可能同时下载同一个 json；两个任务
/// 同时写同一个 `.part` 会互相删文件、导致校验失败。协调器保证同一路径
/// 同一时刻只有一个 job 真正在跑，后来者直接复用前者的结果。
///
/// 纯 Dart，无 IO、可单测。
library;

import 'dart:async';

class _InFlight {
  final Future<Object?> future;
  _InFlight(this.future);
}

class DownloadCoordinator {
  final Map<String, _InFlight> _active = <String, _InFlight>{};

  /// 规范化路径：统一分隔符、大小写，作为 single-flight 的 key。
  static String normalize(String path) => path
      .replaceAll('\\', '/')
      .toLowerCase()
      .replaceAll(RegExp(r'/+'), '/');

  /// 是否有一个任务正在写这个路径。
  bool isActive(String path) => _active.containsKey(normalize(path));

  /// 当前在途任务数（UI / 测试用）。
  int get activeCount => _active.length;

  /// 对同一 [path] 串行化 [job]：
  /// - 若该路径无在途任务，执行 job 并登记；
  /// - 若有，直接等待并返回前者的结果（job 不会被执行第二次）。
  /// 无论成功失败都会清理登记，后续调用可重新执行。
  Future<T> runExclusive<T>(String path, Future<T> Function() job) async {
    final key = normalize(path);
    final existing = _active[key];
    if (existing != null) {
      return (await existing.future) as T;
    }
    final completer = Completer<Object?>();
    final record = _InFlight(completer.future);
    // 无后来者监听时，completeError 会产生 unhandled async error。
    // 挂一个空 catchError 吸收；后来者 await existing.future 仍能拿到错误。
    completer.future.catchError((_) => null);
    _active[key] = record;
    try {
      final result = await job();
      completer.complete(result);
      return result;
    } catch (e, st) {
      completer.completeError(e, st);
      rethrow;
    } finally {
      // 只清理自己登记的那条，避免误删后来者新建的同 key 记录。
      if (identical(_active[key], record)) {
        _active.remove(key);
      }
    }
  }

  /// 清空所有登记（测试 / 重置用；不会取消在途 job）。
  void clear() => _active.clear();
}
