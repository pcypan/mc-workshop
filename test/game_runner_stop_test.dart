/// 多开会话「点了关闭却关不掉」回归测试。
///
/// 旧实现里 stop() 在 _process 为 null（准备资源 / Process.start 之前）时
/// 直接 return，停止请求被吞掉：会话卡在列表中关不掉，甚至随后又把游戏
/// 启动起来。这里用注入的假进程验证停止请求会排队，launch() 在启动前和
/// 拿到进程后都会检查，不依赖真实 Minecraft / Java。
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/launcher/game_process.dart';
import 'package:mc_localizer_flutter/launcher/launch_plan.dart';
import 'package:mc_localizer_flutter/launcher/version_meta.dart';

LaunchPlan _plan() => LaunchPlan(
      javaPath: 'fake-java',
      jvmArgs: const [],
      mainClass: 'net.minecraft.client.main.Main',
      gameArgs: const [],
      workingDir: Directory.systemTemp.path,
      meta: VersionMeta.fromJson({'id': 'test'}),
      missingFiles: const [],
      warnings: const [],
      // 不存在的 jar：extractNatives 只记录错误并快速返回，不碰真实文件。
      nativeExtractions: const [
        NativeExtraction('__no_such_native__.jar', '__unused__', []),
      ],
    );

/// 可控的假进程：exitCode 由测试决定何时完成，不启动任何真实进程。
class _FakeProcess implements Process {
  final int _pid;
  final Completer<int> _exitCode = Completer<int>();
  final StreamController<List<int>> _stdout = StreamController<List<int>>();
  final StreamController<List<int>> _stderr = StreamController<List<int>>();

  _FakeProcess(this._pid);

  @override
  int get pid => _pid;

  @override
  Future<int> get exitCode => _exitCode.future;

  @override
  Stream<List<int>> get stdout => _stdout.stream;

  @override
  Stream<List<int>> get stderr => _stderr.stream;

  @override
  bool kill([ProcessSignal signal = ProcessSignal.sigterm]) {
    if (!_exitCode.isCompleted) _exitCode.complete(1);
    return true;
  }

  @override
  noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);

  void finish(int code) {
    if (!_exitCode.isCompleted) _exitCode.complete(code);
  }

  void dispose() {
    _stdout.close();
    _stderr.close();
  }
}

void main() {
  test('准备资源期间点停止：取消启动且不创建进程', () async {
    var startCalls = 0;
    final runner = GameRunner(
      startProcess: (
        String executable,
        List<String> arguments, {
        required String workingDirectory,
        required Map<String, String> environment,
      }) async {
        startCalls++;
        throw StateError('不应启动进程');
      },
      terminateProcess: (_) async => true,
    );
    addTearDown(runner.dispose);

    // 让 launch 进入 preparing 阶段后、在进程创建前点停止。
    final launchFuture = runner.launch(_plan());
    await runner.stop();
    final result = await launchFuture;

    expect(startCalls, 0, reason: '准备阶段已请求停止，绝不能再启动游戏进程');
    expect(result.stoppedByUser, isTrue);
    expect(result.crashed, isFalse);
    expect(runner.phase, GamePhase.exited);
    expect(
      runner.lines.any((l) => l.contains('启动已取消')),
      isTrue,
      reason: '日志要说明是用户主动关闭，而不是崩溃',
    );
  });

  test('启动竞态：进程刚起来就收到停止请求，会立刻终止', () async {
    var terminateCalls = 0;
    late _FakeProcess fake;
    late final GameRunner runner;
    runner = GameRunner(
      startProcess: (
        String executable,
        List<String> arguments, {
        required String workingDirectory,
        required Map<String, String> environment,
      }) async {
        // 进程创建后、launch 检查 _stopRequested 前，注入停止请求。
        fake = _FakeProcess(424242);
        await runner.stop();
        return fake;
      },
      terminateProcess: (p) async {
        terminateCalls++;
        (p as _FakeProcess).kill();
        return true;
      },
    );
    addTearDown(runner.dispose);

    final result = await runner.launch(_plan());

    expect(terminateCalls, 1, reason: '竞态下刚启动的进程必须被终止');
    expect(result.stoppedByUser, isTrue);
    expect(result.crashed, isFalse);
    fake.dispose();
  });
}
