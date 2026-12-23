/// 游戏进程的启动、日志采集与退出判定。
///
/// 只负责「把计划跑起来并如实汇报」：不改参数、不猜结果。
/// 崩溃归因在 crash_analyzer.dart 里做。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../core/workshop_apply.dart' show ensureLocalizePackEnabled;
import 'launch_plan.dart';

/// 判定一行日志是否说明游戏已经真正跑起来（可进「运行中」阶段）。
///
/// 1.20 及以前：`[12:00:00] [main/INFO]: Setting user: Steve`
/// 26.x 起：`2026-12-03T01:20:31.310166300Z main INFO Starting game`
/// 老式关键词仍保留，新增对新 log4j2 直出格式的兼容。
bool isGameStartMilestone(String line) {
  if (line.contains('Setting user:') ||
      line.contains('Backend library:') ||
      line.contains('Loading Minecraft')) {
    return true;
  }
  return line.contains('[main/INFO]') ||
      RegExp(r'\bmain\s+INFO\b').hasMatch(line);
}

enum GamePhase {
  idle('未启动'),
  preparing('准备资源'),
  starting('启动中'),
  running('运行中'),
  exited('已退出');

  final String label;
  const GamePhase(this.label);
}

class GameResult {
  final int exitCode;
  final Duration duration;
  final bool crashed;
  final bool stoppedByUser;
  final String? crashReportPath;
  final String tail; // 日志尾部
  /// 崩溃现场的补充证据：hs_err_pid*.log 与 crash-reports 正文。
  /// JVM 硬崩（原生访问越界 / 显卡驱动）时 latest.log 往往是断的，
  /// 真正的线索只在这里；正常退出时为空。
  final String evidence;
  const GameResult({
    required this.exitCode,
    required this.duration,
    required this.crashed,
    required this.crashReportPath,
    required this.tail,
    this.stoppedByUser = false,
    this.evidence = '',
  });
}

/// 一次启动会话。UI 持有它来显示日志、停止游戏。
class GameRunner {
  final List<String> lines = [];
  final _lineCtrl = StreamController<String>.broadcast();
  final _phaseCtrl = StreamController<GamePhase>.broadcast();

  Process? _process;
  GamePhase _phase = GamePhase.idle;
  DateTime? _startedAt;
  bool _stopping = false;
  // 用户点了停止，但进程可能还没创建（准备资源 / Process.start 期间）。
  // 这个标志让停止请求「排队」，launch() 在拿到进程前后都会检查它。
  bool _stopRequested = false;
  bool _menuLogged = false;

  static const int _maxLines = 4000;

  /// 进程启动钩子。默认走真实 Process.start；测试可注入假实现，
  /// 验证「停止请求在准备阶段/启动竞态下也能取消会话」。
  final Future<Process> Function(
    String executable,
    List<String> arguments, {
    required String workingDirectory,
    required Map<String, String> environment,
  }) _startProcess;

  /// 进程终止钩子。默认走 taskkill / kill；测试注入假实现避免误杀进程。
  /// 返回是否真的由我们结束了进程（用于判定 stoppedByUser）。
  final Future<bool> Function(Process p) _terminateProcess;

  GameRunner({
    Future<Process> Function(
      String executable,
      List<String> arguments, {
      required String workingDirectory,
      required Map<String, String> environment,
    })?
    startProcess,
    Future<bool> Function(Process p)? terminateProcess,
  })  : _startProcess = startProcess ?? _defaultStartProcess,
        _terminateProcess = terminateProcess ?? _defaultTerminateProcess;

  static Future<Process> _defaultStartProcess(
    String executable,
    List<String> arguments, {
    required String workingDirectory,
    required Map<String, String> environment,
  }) =>
      Process.start(
        executable,
        arguments,
        workingDirectory: workingDirectory,
        runInShell: false,
        environment: environment,
      );

  static Future<bool> _defaultTerminateProcess(Process p) async {
    var killed = false;
    try {
      if (Platform.isWindows) {
        final r = await Process.run(
          'taskkill',
          ['/PID', '${p.pid}', '/T', '/F'],
        );
        // 进程已经自行退出时 taskkill 会失败。此时不能标记「用户停止」，
        // 否则恰好发生在点击停止前的真实崩溃会被吞掉诊断。
        killed = r.exitCode == 0;
      } else {
        killed = p.kill(ProcessSignal.sigterm);
      }
    } catch (_) {
      try {
        killed = p.kill();
      } catch (_) {}
    }
    return killed;
  }

  GamePhase get phase => _phase;
  bool get running => _process != null;
  Stream<String> get output => _lineCtrl.stream;
  Stream<GamePhase> get phases => _phaseCtrl.stream;
  int? get pid => _process?.pid;

  void _emit(String line) {
    lines.add(line);
    if (lines.length > _maxLines) {
      lines.removeRange(0, lines.length - _maxLines);
    }
    if (!_lineCtrl.isClosed) _lineCtrl.add(line);
  }

  void _setPhase(GamePhase p) {
    if (_phase == p) return;
    _phase = p;
    if (!_phaseCtrl.isClosed) _phaseCtrl.add(p);
  }

  /// 启动游戏。[plan.ready] 必须为 true（缺文件时调用方应先补全）。
  ///
  /// [onPhase] 在准备阶段就会收到 preparing，方便 UI 立刻给出反馈。
  Future<GameResult> launch(
    LaunchPlan plan, {
    void Function(GamePhase)? onPhase,
  }) async {
    if (running) throw StateError('游戏已在运行');
    if (plan.javaPath.isEmpty) throw StateError('未指定 Java 运行时');
    _stopping = false;
    // 新一次启动：清掉上一轮残留的停止请求，否则会被误取消。
    _stopRequested = false;
    _menuLogged = false;
    _startedAt = DateTime.now();
    _setPhase(GamePhase.preparing);
    onPhase?.call(_phase);

    final (_, nativeErrors) = await extractNatives(plan);
    for (final e in nativeErrors) {
      _emit('[启动器] $e');
    }

    // 准备资源耗时较长，用户可能已经在此时点了关闭：别再启动进程。
    if (_stopRequested) {
      _setPhase(GamePhase.exited);
      onPhase?.call(_phase);
      _emit('[启动器] 启动已取消（用户关闭会话）');
      return GameResult(
        exitCode: 0,
        duration: DateTime.now().difference(_startedAt ?? DateTime.now()),
        crashed: false,
        stoppedByUser: true,
        crashReportPath: null,
        tail: lines.join('\n'),
      );
    }

    _setPhase(GamePhase.starting);
    onPhase?.call(_phase);

    // 启动前兜底：把本工具的汉化资源包补回 options.txt 的启用列表。
    // 放在这里而不是「应用」时：游戏运行中写会被退出时覆写，只有启动前写入
    // 才会被本次读取。失败只记日志，不阻断启动。
    final ensure = ensureLocalizePackEnabled(
      plan.workingDir,
      // 实例 json 的 inheritsFrom 是纯 MC 版本（Forge/NeoForge）；原版用 id。
      mcVersion: plan.meta.inheritsFrom ?? plan.meta.id,
    );
    if (ensure.changed) {
      _emit('[启动器] 已自动启用汉化资源包：${ensure.packName}');
    }
    for (final w in ensure.warnings) {
      _emit('[启动器] 汉化资源包：$w');
    }

    _emit('[启动器] Java: ${plan.javaPath}');
    _emit('[启动器] 主类: ${plan.mainClass}');
    _emit('[启动器] 游戏目录: ${plan.workingDir}');
    _emit('[启动器] 命令行长度: ${plan.commandLine.join(' ').length} 字符');

    final args = plan.commandLine.sublist(1);
    final Process p;
    try {
      p = await _startProcess(
        plan.javaPath,
        args,
        workingDirectory: plan.workingDir,
        environment: ({
          ...Platform.environment,
        }..remove('JAVA_TOOL_OPTIONS')
          ..remove('_JAVA_OPTIONS')), // 避免外部注入参数污染启动命令行
      );
    } catch (e) {
      _setPhase(GamePhase.exited);
      _emit('[启动器] 启动失败：$e');
      return GameResult(
        exitCode: -1,
        duration: Duration.zero,
        crashed: true,
        crashReportPath: null,
        tail: lines.join('\n'),
      );
    }

    _process = p;
    final phaseSub = p.stdout
        .transform(const Utf8Decoder(allowMalformed: true))
        .transform(const LineSplitter())
        .listen(_onStdoutLine);
    final errSub = p.stderr
        .transform(const Utf8Decoder(allowMalformed: true))
        .transform(const LineSplitter())
        .listen(_onStdoutLine);

    // 竞态：用户在 Process.start() 等待期间点了关闭。此时 _process 原本为
    // null，stop() 只记下请求就返回了；进程刚起来必须立刻杀掉，否则会话
    // 会出现「点了关闭却反而开起来」。
    if (_stopRequested) {
      _emit('[启动器] 启动已取消（用户关闭会话），正在结束刚启动的进程');
      await _killCurrentProcess();
    }

    final code = await p.exitCode;
    await phaseSub.cancel();
    await errSub.cancel();
    _process = null;
    final dur = DateTime.now().difference(_startedAt ?? DateTime.now());
    final crashed = code != 0 && !_stopping;
    _setPhase(GamePhase.exited);
    onPhase?.call(_phase);
    _emit('[启动器] 游戏${crashed ? '异常退出' : '已退出'}，退出码 $code，'
        '时长 ${_fmtDuration(dur)}');

    String? report;
    var evidence = '';
    if (crashed) {
      report = _latestCrashReport(plan.workingDir, since: _startedAt);
      if (report != null) _emit('[启动器] 崩溃报告：$report');
      evidence = readCrashEvidence(plan.workingDir, since: _startedAt);
      if (evidence.isNotEmpty) _emit('[启动器] 已收集 JVM 崩溃现场（hs_err / crash-report）');
    }
    return GameResult(
      exitCode: code,
      duration: dur,
      crashed: crashed,
      stoppedByUser: _stopping,
      crashReportPath: report,
      evidence: evidence,
      tail: lines.length > 200
          ? lines.sublist(lines.length - 200).join('\n')
          : lines.join('\n'),
    );
  }

  void _onStdoutLine(String line) {
    if (line.trim().isEmpty) return;
    _emit(line);
    // 阶段判定：兼容旧版 `[main/INFO]` 与 MC 26.x 的 `Z main INFO` 两种日志格式。
    if (_phase == GamePhase.starting && isGameStartMilestone(line)) {
      _setPhase(GamePhase.running);
    }
    if (_phase == GamePhase.running && !_menuLogged &&
        (line.contains('Sound engine started') ||
            line.contains('OpenAL initialized') ||
            line.contains('Narrator library'))) {
      _menuLogged = true;
      _emit('[启动器] 已进入游戏主界面');
    }
  }

  /// 停止游戏：优先走 taskkill 结束进程树（Windows 上 java 会派生子进程）。
  ///
  /// 进程可能还没创建（准备资源 / Process.start 之间），这时先记下请求：
  /// [launch] 在启动前和拿到进程后都会检查 [_stopRequested]，不会漏掉。
  Future<void> stop() async {
    _stopRequested = true;
    await _killCurrentProcess();
  }

  /// 结束当前进程并等它真正退出。stop() 与「启动竞态取消」共用。
  Future<void> _killCurrentProcess() async {
    final p = _process;
    if (p == null) return;
    final killed = await _terminateProcess(p);
    if (killed) _stopping = true;
    // 等到进程确实退出再返回，调用方 stop() 后立刻 launch() 不会撞上
    // 「游戏已在运行」的状态检查。
    try {
      await p.exitCode.timeout(const Duration(seconds: 10));
    } catch (_) {}
    if (identical(_process, p)) _process = null;
  }

  void dispose() {
    _lineCtrl.close();
    _phaseCtrl.close();
  }
}

String _fmtDuration(Duration d) {
  final m = d.inMinutes;
  final s = d.inSeconds % 60;
  if (m <= 0) return '$s 秒';
  return '$m 分 $s 秒';
}

/// 找到最近修改的 crash-report（内含 "Minecraft Crash Report" 才算）。
String? _latestCrashReport(String gameDir, {DateTime? since}) {
  final dir = Directory('$gameDir${Platform.pathSeparator}crash-reports');
  if (!dir.existsSync()) return null;
  File? best;
  DateTime? bestTime;
  try {
    for (final e in dir.listSync()) {
      if (e is! File || !e.path.toLowerCase().endsWith('.txt')) continue;
      final t = e.lastModifiedSync();
      if (bestTime == null || t.isAfter(bestTime)) {
        best = e;
        bestTime = t;
      }
    }
  } catch (_) {}
  if (best == null) return null;
  if (bestTime != null) {
    // 必须是本次启动之后写出的报告，避免把上一次崩溃的诊断张冠李戴。
    // 放宽 2 秒以容忍文件系统时间戳精度。
    if (since != null &&
        !bestTime.isAfter(since.subtract(const Duration(seconds: 2)))) {
      return null;
    }
    // 只认最近 10 分钟内的报告，避免把上个月的崩溃算到这次头上。
    if (DateTime.now().difference(bestTime) > const Duration(minutes: 10)) {
      return null;
    }
  }
  return best.path;
}

/// 读取实例的 logs/latest.log 尾部（崩溃分析 / 用户排查用）。
String readLogTail(String gameDir, {int lines = 200}) {
  final f = File(
    '$gameDir${Platform.pathSeparator}logs${Platform.pathSeparator}latest.log',
  );
  if (!f.existsSync()) return '';
  try {
    final all = f.readAsLinesSync();
    final start = all.length > lines ? all.length - lines : 0;
    return all.sublist(start).join('\n');
  } catch (_) {
    return '';
  }
}

/// 收集崩溃现场证据：`hs_err_pid*.log`（JVM 致命错误）+ `crash-reports/*.txt`。
///
/// 为什么需要它：原生崩溃（`EXCEPTION_ACCESS_VIOLATION`、显卡驱动、OpenGL）
/// 时 JVM 直接被系统终止，`latest.log` 停在崩溃前一行，只有 hs_err 里记着
/// 出错的 native 帧与显存信息。之前的分析器只吃 latest.log，这类崩溃只能
/// 落到「未匹配到已知特征」的兜底提示。
///
/// [since] 给定时只接受该时刻之后写出的文件（容忍 2 秒时间戳误差），
/// 避免把上一次崩溃的原因算到这次头上。内容过大会截断，保留头部特征
/// （hs_err 的问题帧、crash report 的 Description 都在前面）。
String readCrashEvidence(
  String gameDir, {
  DateTime? since,
  int maxChars = 60000,
}) {
  final sep = Platform.pathSeparator;
  final floor = since?.subtract(const Duration(seconds: 2));

  File? newestIn(String dir, bool Function(String path) accept) {
    final d = Directory(dir);
    if (!d.existsSync()) return null;
    File? best;
    DateTime? bestTime;
    try {
      for (final e in d.listSync()) {
        if (e is! File) continue;
        if (!accept(e.path)) continue;
        final t = e.lastModifiedSync();
        if (floor != null && !t.isAfter(floor)) continue;
        if (bestTime == null || t.isAfter(bestTime)) {
          best = e;
          bestTime = t;
        }
      }
    } catch (_) {}
    return best;
  }

  final parts = <String>[];
  // ① JVM 致命错误日志：直接放在游戏工作目录。
  final hsErr = newestIn(
    gameDir,
    (p) => p
        .split(sep)
        .last
        .toLowerCase()
        .startsWith('hs_err_pid'),
  );
  if (hsErr != null) {
    try {
      parts.add(
        '===== JVM 致命错误日志 (${hsErr.path.split(sep).last}) =====\n'
        '${hsErr.readAsStringSync()}',
      );
    } catch (_) {}
  }
  // ② 游戏自己的 crash-reports。
  final crash = newestIn(
    '$gameDir${sep}crash-reports',
    (p) => p.toLowerCase().endsWith('.txt'),
  );
  if (crash != null) {
    try {
      parts.add(
        '===== 游戏崩溃报告 (${crash.path.split(sep).last}) =====\n'
        '${crash.readAsStringSync()}',
      );
    } catch (_) {}
  }
  if (parts.isEmpty) return '';
  final text = parts.join('\n\n');
  if (text.length <= maxChars) return text;
  return '${text.substring(0, maxChars)}\n…（崩溃现场过长，已截断）';
}
