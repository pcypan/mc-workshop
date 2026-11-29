/// 多开会话注册表：管理多个同时运行的游戏实例。
///
/// 设计取舍：
/// - 一会话一 `GameRunner`（GameRunner 自身只跑一次 launch，状态天然隔离）。
/// - 注册表只负责登记 / 查询 / 停止，不碰启动参数、不改 GameRunner 行为。
/// - 会话 id 用「实例 id + 序号」保证同实例可多开；natives 目录由调用方按
///   session tag 隔离（见 LaunchSettings.nativesTag）。
/// - runner 工厂可注入，便于纯 Dart 单测（不真正启动进程）。
library;

import 'dart:async';

import 'game_process.dart';
import 'launch_plan.dart';

/// 会话视图（给 UI 渲染），只读快照。
class GameSessionView {
  final String id;
  final String instanceId;
  final int? pid;
  final GamePhase phase;
  final List<String> recentLines;

  const GameSessionView({
    required this.id,
    required this.instanceId,
    this.pid,
    this.phase = GamePhase.idle,
    this.recentLines = const [],
  });

  bool get running =>
      phase == GamePhase.running ||
      phase == GamePhase.starting ||
      phase == GamePhase.preparing;
}

class _Session {
  final String id;
  final String instanceId;
  final GameRunner runner;
  StreamSubscription<String>? logSub;
  StreamSubscription<GamePhase>? phaseSub;
  Future<GameResult>? result;
  GamePhase phase = GamePhase.idle;

  _Session({
    required this.id,
    required this.instanceId,
    required this.runner,
  });

  void dispose() {
    logSub?.cancel();
    phaseSub?.cancel();
    runner.dispose();
  }
}

/// 多开会话注册表。
class GameSessionRegistry {
  final Map<String, _Session> _sessions = <String, _Session>{};
  final GameRunner Function() _factory;
  int _seq = 0;

  GameSessionRegistry({GameRunner Function()? factory})
      : _factory = factory ?? GameRunner.new;

  /// 当前活跃（已登记）会话数。
  int get count => _sessions.length;
  bool get isEmpty => _sessions.isEmpty;

  /// 生成一个不冲突的会话 id：`instanceId#N`（N 从 1 起，跳过已占用）。
  String nextId(String instanceId) {
    var n = ++_seq;
    while (_sessions.containsKey('$instanceId#$n')) {
      n = ++_seq;
    }
    return '$instanceId#$n';
  }

  /// 启动一个新会话。返回 session id。
  /// [onLog] 收到本会话的日志行，[onPhase] 收到阶段变化。
  /// 会话退出后自动从注册表摘除（停止按钮随即消失）。
  String launch(
    String instanceId,
    LaunchPlan plan, {
    void Function(String line)? onLog,
    void Function(GamePhase phase)? onPhase,
  }) {
    final id = nextId(instanceId);
    final runner = _factory();
    final session = _Session(id: id, instanceId: instanceId, runner: runner);
    session.logSub = runner.output.listen((line) {
      onLog?.call(line);
    });
    session.phaseSub = runner.phases.listen((p) {
      session.phase = p;
      onPhase?.call(p);
    });
    _sessions[id] = session;

    final future = runner.launch(plan);
    session.result = future;
    future.whenComplete(() {
      // 只在仍是同一个会话对象时移除，避免误删重开的同 id 会话。
      if (identical(_sessions[id], session)) {
        _sessions.remove(id);
        session.dispose();
      }
    });
    return id;
  }

  /// 按 session id 停止一个会话；不存在时静默返回。
  Future<void> stop(String id) async {
    final s = _sessions[id];
    if (s == null) return;
    await s.runner.stop();
  }

  /// 关闭全部会话（并发停止，等全部结束）。
  Future<void> stopAll() async {
    final all = _sessions.values.toList();
    await Future.wait([for (final s in all) s.runner.stop()]);
  }

  /// 当前会话快照（按登记顺序）。
  List<GameSessionView> snapshot() => [
        for (final s in _sessions.values)
          GameSessionView(
            id: s.id,
            instanceId: s.instanceId,
            pid: s.runner.pid,
            phase: s.phase,
            recentLines: s.runner.lines.length > 8
                ? s.runner.lines.sublist(s.runner.lines.length - 8)
                : List<String>.from(s.runner.lines),
          ),
      ];

  bool isRunning(String id) => _sessions.containsKey(id);

  /// 释放订阅资源（页面 dispose 时调用）。
  /// 不杀游戏进程——游戏应独立于启动器窗口存活；要关全部请显式调用 [stopAll]。
  void dispose() {
    for (final s in _sessions.values) {
      s.dispose();
    }
    _sessions.clear();
  }
}
