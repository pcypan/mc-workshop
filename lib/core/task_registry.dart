/// 全局任务中心：集中登记正在运行的长任务，供任务中心面板展示与 Esc 批量取消。
///
/// 设计原则（重要，改动前先读）：
/// - **不接管**各页面原有的取消实现。页面最清楚怎么停自己的活
///   （CancellableTask.kill / bool 标志 / 下载轮询回调各不相同），这里只登记
///   一个 `cancel` 入口，调用它等价于按页面自己的取消按钮。
/// - **幂等**：同一 id 重复注册覆盖旧任务；重复注销/结束安全。
/// - **纯 Dart**：不依赖 Flutter，可在 `package:test` 下直接单测；UI 通过
///   addListener 订阅变化即可（见 TaskCenterPanel）。
/// - 只在 UI isolate 内使用，无需加锁。
///
/// 批量翻译（batch_tab）与单文件机翻（single_file_tab）用页面内部 bool 标志
/// + 进度回调抛异常的协作式取消；两者都已登记进本注册表，Esc 全局取消与
/// 任务中心面板可触发其取消入口（见各自的 TaskRegistry.register 调用）。
/// 它们未走 CancellableTask，取消是协作式的：在途 API 批次需等返回才停。
library;

import 'dart:collection';

import 'diagnostics/translate_diagnostics.dart' show TaskProgressStore;

/// 任务状态。done / cancelled / error 的任务会进入「最近完成」历史，
/// running 的任务才是当前活跃任务。
enum TaskStatus { running, done, cancelled, error }

/// 一条已登记的任务。
class TaskEntry {
  final String id;
  final String label;
  /// null = 不确定进度（诚实进度原则：不伪造百分比）。
  final double? progress;
  final TaskStatus status;
  final DateTime startedAt;
  /// 唯一的取消入口；done/cancelled/error 状态下为 null。
  final void Function()? cancel;

  const TaskEntry._({
    required this.id,
    required this.label,
    required this.progress,
    required this.status,
    required this.startedAt,
    this.cancel,
  });

  bool get isRunning => status == TaskStatus.running;

  /// 供 UI 显示的进度百分比（0~100）；不确定进度返回 null。
  int? get percent {
    final p = progress;
    if (p == null) return null;
    return (p.clamp(0.0, 1.0) * 100).round();
  }
}

/// 全局任务注册表（单例）。
class TaskRegistry {
  TaskRegistry._();

  static final TaskRegistry instance = TaskRegistry._();

  final LinkedHashMap<String, TaskEntry> _active = LinkedHashMap();
  final List<TaskEntry> _history = [];
  /// 历史最多保留多少条，防止长时间运行后无限增长。
  static const int maxHistory = 12;
  int _seq = 0;
  final List<void Function()> _listeners = [];
  /// 可选落盘钩子：由 main 注入 userdata/task_progress.json；
  /// 未注入时纯内存，测试与旧调用方零副作用。
  TaskProgressStore? _progressStore;

  // ---- 看门狗（纯计算 + 告警，绝不自动替页面改状态）----
  /// 超过该时长没有 updateProgress 的任务视为「陈旧」。null=关闭。
  Duration? _stallAfter;
  /// 检查周期；仅用于触发一次告警回调，不改变任务状态。
  Duration _watchdogInterval = const Duration(seconds: 15);
  /// 陈旧告警回调；同一条任务只告警一次，直到进度更新或任务结束。
  void Function(TaskEntry entry)? _onStalled;
  /// 可注入时间源，便于单测；生产用 DateTime.now。
  DateTime Function() _now = DateTime.now;
  final Set<String> _stallWarned = {};
  final Map<String, DateTime> _lastProgress = {};

  /// 活跃任务（按登记顺序）。
  List<TaskEntry> get active => List.unmodifiable(_active.values);
  /// 最近结束的任务（最新在前）。
  List<TaskEntry> get history => List.unmodifiable(_history);
  bool get hasActive => _active.isNotEmpty;
  int get activeCount => _active.length;

  void addListener(void Function() listener) => _listeners.add(listener);
  void removeListener(void Function() listener) => _listeners.remove(listener);

  /// 注入进度快照存储；传 null 关闭落盘。
  void configureProgressPersistence(TaskProgressStore? store) {
    _progressStore = store;
  }

  /// 建议的轮询周期，供 UI/main 定时调用 [checkStalled]。
  Duration get watchdogInterval => _watchdogInterval;

  /// 配置看门狗。只做「检测 + 告警」，不会自动取消或改任务状态：
  /// 同步死循环时 UI isolate 被占满，自动取消也跑不起来；把陈旧任务暴露出来
  /// （面板可显示 + onStalled 可提示）才是诚实且安全的做法。
  /// [stallAfter] 传 null 关闭；[now] 仅供测试注入。
  void configureWatchdog({
    Duration? stallAfter,
    Duration? interval,
    void Function(TaskEntry entry)? onStalled,
    DateTime Function()? now,
  }) {
    _stallAfter = stallAfter;
    if (interval != null) _watchdogInterval = interval;
    _onStalled = onStalled;
    if (now != null) _now = now;
    if (stallAfter == null) _stallWarned.clear();
  }

  /// 当前「陈旧」的活跃任务（超过阈值未更新进度）。
  List<TaskEntry> get stalled {
    final threshold = _stallAfter;
    if (threshold == null) return const [];
    final t = _now();
    return _active.values
        .where((e) => t.difference(_lastProgress[e.id] ?? e.startedAt) > threshold)
        .toList(growable: false);
  }

  /// 由 main 定期调用（或 UI 轮询）；同一任务只回调一次告警。
  void checkStalled({DateTime? now}) {
    final threshold = _stallAfter;
    if (threshold == null) return;
    final t = now ?? _now();
    for (final e in _active.values) {
      if (!e.isRunning) continue;
      if (t.difference(_lastProgress[e.id] ?? e.startedAt) <= threshold) continue;
      if (!_stallWarned.add(e.id)) continue;
      _onStalled?.call(e);
    }
  }

  void _persist(TaskEntry e) {
    final store = _progressStore;
    if (store == null) return;
    try {
      store.upsert(
        id: e.id,
        label: e.label,
        progress: e.progress,
        status: e.status.name,
        startedAt: e.startedAt,
      );
    } catch (_) {}
  }

  void _notify() {
    // 复制一份再遍历：监听器里可能移除自己。
    for (final l in List<void Function()>.of(_listeners)) {
      l();
    }
  }

  /// 登记一条任务并返回 id（供后续 update/finish/unregister）。
  ///
  /// [cancel] 必须真正停止工作；传 null 表示该任务不可取消（如一次性短操作）。
  /// 需要覆盖同一 id 时传 [id]（例如同一页面重新跑一轮）。
  String register({
    required String label,
    void Function()? cancel,
    String? id,
    double? progress,
  }) {
    final taskId = id ?? 'task_${++_seq}';
    final now = _now();
    _active[taskId] = TaskEntry._(
      id: taskId,
      label: label,
      progress: progress,
      status: TaskStatus.running,
      startedAt: now,
      cancel: cancel,
    );
    _lastProgress[taskId] = now;
    _stallWarned.remove(taskId);
    _persist(_active[taskId]!);
    _notify();
    return taskId;
  }

  /// 更新进度；不确定进度传 null。任务不存在时静默忽略。
  void updateProgress(String id, double? progress) {
    final e = _active[id];
    if (e == null) return;
    _active[id] = TaskEntry._(
      id: e.id,
      label: e.label,
      progress: progress,
      status: e.status,
      startedAt: e.startedAt,
      cancel: e.cancel,
    );
    // 进度一更新就重置看门狗计时，并允许后续再次告警。
    _lastProgress[id] = _now();
    _stallWarned.remove(id);
    _persist(_active[id]!);
    _notify();
  }

  /// 结束任务：从活跃列表移出、写入历史。[status] 默认 done。
  void finish(String id, {TaskStatus status = TaskStatus.done}) {
    final e = _active.remove(id);
    if (e == null) return;
    _lastProgress.remove(id);
    _stallWarned.remove(id);
    final done = TaskEntry._(
      id: e.id,
      label: e.label,
      progress: e.progress,
      status: status,
      startedAt: e.startedAt,
    );
    _history.insert(0, done);
    if (_history.length > maxHistory) {
      _history.removeRange(maxHistory, _history.length);
    }
    _persist(done);
    _notify();
  }

  /// 立即移除一条任务且不写历史（如页面 dispose 时的静默清理）。
  void unregister(String id) {
    if (_active.remove(id) == null) return;
    _lastProgress.remove(id);
    _stallWarned.remove(id);
    try {
      _progressStore?.remove(id);
    } catch (_) {}
    _notify();
  }

  /// 取消一条活跃任务；返回是否真的调用了取消入口。
  bool cancelOne(String id) {
    final e = _active[id];
    if (e == null) return false;
    final cancel = e.cancel;
    if (cancel == null) return false;
    cancel();
    return true;
  }

  /// Esc 全局取消：一次性取消所有可取消的活跃任务，返回实际取消的条数。
  ///
  /// 不直接把状态改成 cancelled——各页面自己的取消回调会走完异常路径并调用
  /// finish(status: cancelled)，这里只负责触发入口，避免状态两处写。
  int cancelAll() {
    var n = 0;
    // 复制 id：取消回调可能同步触发 finish 改变 _active。
    for (final id in List<String>.of(_active.keys)) {
      if (cancelOne(id)) n++;
    }
    return n;
  }

  /// 仅供测试：清空所有状态。
  void clearForTest() {
    _active.clear();
    _history.clear();
    _lastProgress.clear();
    _stallWarned.clear();
    _seq = 0;
    _notify();
  }
}
