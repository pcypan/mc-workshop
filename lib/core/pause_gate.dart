/// 协作式暂停门闸（纯 Dart，可单测）。
///
/// 用于长翻译任务：worker 每取下一个任务前 [wait] 一次。暂停时 [wait] 阻塞，
/// [resume] 唤醒所有等待者继续；不暂停时 [wait] 立即返回，零开销。
///
/// 语义与取消正交：取消是抛异常终止（见 BatchCancelled），暂停只是挂起，
/// 已完成的结果保留。二者可叠加（暂停中被取消 → wait 醒来后照常抛异常）。
library;

import 'dart:async';

class PauseGate {
  Completer<void>? _gate;

  bool get isPaused => _gate != null;

  void pause() {
    if (_gate != null) return;
    _gate = Completer<void>();
  }

  void resume() {
    final g = _gate;
    if (g == null) return;
    _gate = null;
    if (!g.isCompleted) g.complete();
  }

  void toggle() => isPaused ? resume() : pause();

  /// 暂停时阻塞直到 [resume]；未暂停时立即返回。
  /// 抓住当前 completer 引用，避免 pause/resume 快速切换时丢失唤醒。
  Future<void> wait() async {
    final g = _gate;
    if (g == null) return;
    await g.future;
  }
}
