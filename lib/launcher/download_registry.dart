/// 下载管理会话表：供独立「下载管理」页展示总进度 / 速度 / 剩余文件 /
/// 分块可视化，并支持暂停 / 恢复 / 取消 / 单条重试。
///
/// 设计原则：
/// - **纯 Dart**：不依赖 Flutter，可在 package:test 下直接单测；UI 通过
///   addListener 订阅变化。
/// - **不接管** net_engine 的取消语义：这里只提供协作式的暂停门控与
///   cancel 标志，真正的网络中断仍由 net_engine 的 [NetCancelled] 完成。
/// - **诚实进度**：没有字节数据时进度为 null，不伪造百分比。
library;

import 'dart:async';

/// 单个下载项状态。
enum DownloadItemStatus { queued, running, paused, done, failed, cancelled }

/// 下载会话状态。
enum DownloadSessionStatus { running, paused, done, failed, cancelled }

/// 速度计算的指数平滑系数（0..1，越大越跟手）。
const double _kSpeedAlpha = 0.35;

/// 一条下载项（通常对应一个文件）。
class DownloadItem {
  final String id;
  final String label;
  final String? path;
  final String? url;
  final int expectedBytes;

  DownloadItemStatus status = DownloadItemStatus.queued;
  int bytesDone = 0;
  int bytesTotal = 0;
  /// 分块完成字节数（0 = 非分块下载或未报告）。
  List<int> pieces = const [];
  /// 瞬时速度（字节/秒），EMA 平滑。
  double speedBps = 0;
  String stage = '';
  String error = '';
  DateTime? updatedAt;
  DateTime? _lastSpeedAt;
  int _lastSpeedBytes = 0;

  /// 重新执行这一条所需的信息由会话的 retry 回调提供；这里只记状态。
  DownloadItem({
    required this.id,
    required this.label,
    this.path,
    this.url,
    this.expectedBytes = 0,
  });

  double? get ratio {
    final t = bytesTotal > 0 ? bytesTotal : expectedBytes;
    if (t <= 0) return null;
    return (bytesDone / t).clamp(0.0, 1.0);
  }

  int? get percent {
    final r = ratio;
    return r == null ? null : (r * 100).round();
  }

  bool get isActive =>
      status == DownloadItemStatus.running ||
      status == DownloadItemStatus.paused ||
      status == DownloadItemStatus.queued;

  Map<String, dynamic> toJson() => {
        'id': id,
        'label': label,
        'status': status.name,
        'bytesDone': bytesDone,
        'bytesTotal': bytesTotal > 0 ? bytesTotal : expectedBytes,
        'speedBps': speedBps.round(),
        'error': error,
      };

  /// 字节进度回报。同一时刻的重复回报不刷新速度（避免除零）。
  void update(
    int done,
    int total, {
    List<int>? pieceDone,
    String? stage,
    DateTime? now,
  }) {
    final t = now ?? DateTime.now();
    bytesDone = done;
    if (total > 0) bytesTotal = total;
    if (pieceDone != null) pieces = List<int>.from(pieceDone);
    if (stage != null) this.stage = stage;
    updatedAt = t;
    final last = _lastSpeedAt;
    if (last == null) {
      _lastSpeedAt = t;
      _lastSpeedBytes = done;
      return;
    }
    final dt = t.difference(last).inMilliseconds / 1000.0;
    if (dt <= 0) return;
    final instant = (done - _lastSpeedBytes) / dt;
    if (instant >= 0) {
      speedBps =
          speedBps <= 0 ? instant : speedBps * (1 - _kSpeedAlpha) + instant * _kSpeedAlpha;
    }
    _lastSpeedAt = t;
    _lastSpeedBytes = done;
  }
}

/// 一次批量下载（原版安装 / 补全文件 / 加载器安装等）。
class DownloadSession {
  final String id;
  final String label;
  final DateTime startedAt;
  final List<DownloadItem> items;

  /// 会话级取消：由 UI 调用；net_engine 的 cancel 回调会读取它。
  bool cancelled = false;
  DownloadSessionStatus status = DownloadSessionStatus.running;
  String error = '';
  DateTime? finishedAt;

  /// 单条重试入口：参数是 [item.id]。由发起下载的页面注入。
  final Future<void> Function(String itemId)? retryItem;
  /// 整场重试入口（重新执行整个安装 / 补全流程）。
  final Future<void> Function()? retryAll;

  DownloadSession({
    required this.id,
    required this.label,
    required this.items,
    this.retryItem,
    this.retryAll,
    DateTime? startedAt,
  }) : startedAt = startedAt ?? DateTime.now();

  int get totalFiles => items.length;
  int get doneFiles => items.where((e) => e.status == DownloadItemStatus.done).length;
  int get failedFiles => items.where((e) => e.status == DownloadItemStatus.failed).length;
  int get remainingFiles => items.where((e) => e.isActive).length;

  int get bytesDone => items.fold<int>(0, (a, b) => a + b.bytesDone);
  int get bytesTotal => items.fold<int>(0, (a, b) => a + b.bytesTotal);

  /// 总进度：优先按字节；没有字节数据时按文件数，诚实标注。
  double? get ratio {
    if (bytesTotal > 0) {
      return (bytesDone / bytesTotal).clamp(0.0, 1.0);
    }
    if (totalFiles > 0) return doneFiles / totalFiles;
    return null;
  }

  double get speedBps => items.fold<double>(
        0,
        (a, b) => a + (b.status == DownloadItemStatus.running ? b.speedBps : 0),
      );

  /// 预计剩余秒数；速度为 0 或没有字节数据时返回 null。
  double? get etaSeconds {
    final s = speedBps;
    if (s <= 0 || bytesTotal <= 0) return null;
    final remain = bytesTotal - bytesDone;
    if (remain <= 0) return 0;
    return remain / s;
  }

  void refreshStatus() {
    if (cancelled) {
      status = DownloadSessionStatus.cancelled;
      return;
    }
    if (items.isEmpty) {
      status = DownloadSessionStatus.done;
      return;
    }
    if (items.every((e) => e.status == DownloadItemStatus.done)) {
      status = DownloadSessionStatus.done;
    } else if (items.every((e) =>
        e.status == DownloadItemStatus.done ||
        e.status == DownloadItemStatus.failed ||
        e.status == DownloadItemStatus.cancelled)) {
      status = DownloadSessionStatus.failed;
    } else if (items.any((e) => e.status == DownloadItemStatus.paused)) {
      status = DownloadSessionStatus.paused;
    } else {
      status = DownloadSessionStatus.running;
    }
    if (status == DownloadSessionStatus.done ||
        status == DownloadSessionStatus.failed) {
      finishedAt ??= DateTime.now();
    }
  }
}

/// 全局下载会话注册表（单例，UI isolate 内使用）。
class DownloadRegistry {
  DownloadRegistry._();

  /// 测试 / 隔离实例用：每个实例有独立的会话列表。
  factory DownloadRegistry.testing() => DownloadRegistry._();

  static final DownloadRegistry instance = DownloadRegistry._();

  final List<DownloadSession> _sessions = [];
  final List<void Function()> _listeners = [];
  /// 历史上限；只保留最近若干场，避免长时间运行后无限增长。
  static const int maxSessions = 30;

  List<DownloadSession> get sessions => List.unmodifiable(_sessions);
  List<DownloadSession> get active => _sessions
      .where((e) =>
          e.status == DownloadSessionStatus.running ||
          e.status == DownloadSessionStatus.paused)
      .toList();

  void addListener(void Function() listener) => _listeners.add(listener);
  void removeListener(void Function() listener) => _listeners.remove(listener);

  void _notify() {
    for (final l in List<void Function()>.from(_listeners)) {
      l();
    }
  }

  /// 批量改完状态后手动通知一次 UI（内部 _notify 供单条更新调用）。
  void notifyNow() => _notify();

  DownloadSession start(
    String label, {
    required List<DownloadItem> items,
    Future<void> Function(String itemId)? retryItem,
    Future<void> Function()? retryAll,
  }) {
    final s = DownloadSession(
      id: 'dl_${DateTime.now().microsecondsSinceEpoch}_${_sessions.length}',
      label: label,
      items: items,
      retryItem: retryItem,
      retryAll: retryAll,
    );
    _sessions.insert(0, s);
    _trim();
    _notify();
    return s;
  }

  void _trim() {
    while (_sessions.length > maxSessions) {
      _sessions.removeLast();
    }
  }

  /// 更新一条下载项的字节进度；标为 running 并刷新会话状态。
  void progress(
    DownloadSession session,
    DownloadItem item,
    int done,
    int total, {
    List<int>? pieceDone,
    String? stage,
    DateTime? now,
  }) {
    if (item.status == DownloadItemStatus.paused ||
        item.status == DownloadItemStatus.cancelled) {
      return;
    }
    item.status = DownloadItemStatus.running;
    item.update(done, total, pieceDone: pieceDone, stage: stage, now: now);
    session.refreshStatus();
    _notify();
  }

  void markPaused(DownloadSession session, DownloadItem item) {
    item.status = DownloadItemStatus.paused;
    session.refreshStatus();
    _notify();
  }

  void markRunning(DownloadSession session, DownloadItem item) {
    if (item.status == DownloadItemStatus.paused) {
      item.status = DownloadItemStatus.running;
    }
    session.refreshStatus();
    _notify();
  }

  void markDone(DownloadSession session, DownloadItem item) {
    item.status = DownloadItemStatus.done;
    item.updatedAt = DateTime.now();
    session.refreshStatus();
    _notify();
  }

  void markFailed(DownloadSession session, DownloadItem item, Object error) {
    item.status = DownloadItemStatus.failed;
    item.error = '$error';
    session.refreshStatus();
    _notify();
  }

  void cancelSession(DownloadSession session) {
    session.cancelled = true;
    for (final item in session.items) {
      if (item.isActive) item.status = DownloadItemStatus.cancelled;
    }
    session.refreshStatus();
    _notify();
  }

  /// 重开一条失败项（由页面调用会话注入的 retryItem）。
  Future<void> retryItem(DownloadSession session, DownloadItem item) async {
    final cb = session.retryItem;
    if (cb == null) return;
    item.status = DownloadItemStatus.queued;
    item.error = '';
    item.bytesDone = 0;
    item.speedBps = 0;
    session.cancelled = false;
    session.refreshStatus();
    _notify();
    try {
      await cb(item.id);
    } catch (e) {
      markFailed(session, item, e);
    }
  }

  Future<void> retryAll(DownloadSession session) async {
    final cb = session.retryAll;
    if (cb == null) return;
    for (final item in session.items) {
      if (item.status == DownloadItemStatus.failed ||
          item.status == DownloadItemStatus.cancelled) {
        item.status = DownloadItemStatus.queued;
        item.bytesDone = 0;
        item.error = '';
      }
    }
    session.cancelled = false;
    session.refreshStatus();
    _notify();
    try {
      await cb();
    } catch (e) {
      session.error = '$e';
      session.refreshStatus();
      _notify();
    }
  }

  /// 暂停/恢复由页面持有的 Completer 控制（见 DownloadManager）。
  /// 这里只维护状态，不持有 Completer，避免 UI 关闭后泄漏。
  void togglePause(DownloadSession session, DownloadItem item) {
    if (item.status == DownloadItemStatus.paused) {
      item.status = DownloadItemStatus.running;
    } else if (item.status == DownloadItemStatus.running ||
        item.status == DownloadItemStatus.queued) {
      item.status = DownloadItemStatus.paused;
    }
    session.refreshStatus();
    _notify();
  }

  void clearFinished() {
    _sessions.removeWhere((e) => !e.isRunning);
    _notify();
  }

  void dispose() {
    for (final l in _listeners) {
      // 只通知一次，调用方负责 removeListener。
      l();
    }
  }
}

extension _SessionRunning on DownloadSession {
  bool get isRunning =>
      status == DownloadSessionStatus.running ||
      status == DownloadSessionStatus.paused;
}
