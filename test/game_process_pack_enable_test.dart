// 启动前兜底启用汉化资源包：实测 6 个实例都是「zip 在 resourcepacks 里但
// options.txt 没启用」，玩家看到的中文全是模组自带的。这里验证 launch() 在
// 真正拉起进程之前，把本工具的包补进启用列表并写进日志。
import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/launcher/game_process.dart';
import 'package:mc_localizer_flutter/launcher/launch_plan.dart';
import 'package:mc_localizer_flutter/launcher/version_meta.dart';

String get sep => Platform.pathSeparator;

class _FakeProcess implements Process {
  final Completer<int> _exitCode = Completer<int>();
  final StreamController<List<int>> _stdout = StreamController<List<int>>();
  final StreamController<List<int>> _stderr = StreamController<List<int>>();

  _FakeProcess() {
    // 立刻退出：测试只关心启动前的副作用，不跑真实游戏。
    if (!_exitCode.isCompleted) _exitCode.complete(0);
  }

  @override
  int get pid => 1001;

  @override
  Future<int> get exitCode => _exitCode.future;

  @override
  Stream<List<int>> get stdout => _stdout.stream;

  @override
  Stream<List<int>> get stderr => _stderr.stream;

  @override
  bool kill([ProcessSignal signal = ProcessSignal.sigterm]) => true;

  @override
  noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);

  void dispose() {
    _stdout.close();
    _stderr.close();
  }
}

LaunchPlan _plan(String gameDir) => LaunchPlan(
      javaPath: 'fake-java',
      jvmArgs: const [],
      mainClass: 'net.minecraft.client.main.Main',
      gameArgs: const [],
      workingDir: gameDir,
      meta: VersionMeta.fromJson({'id': 'test'}),
      missingFiles: const [],
      warnings: const [],
      nativeExtractions: const [
        NativeExtraction('__no_such_native__.jar', '__unused__', []),
      ],
    );

void main() {
  test('启动前把未启用的汉化包补进 options.txt，并写一行日志', () async {
    final gameDir = Directory.systemTemp.createTempSync('gp_pack');
    addTearDown(() {
      try {
        gameDir.deleteSync(recursive: true);
      } catch (_) {}
    });
    final rp = Directory('${gameDir.path}${sep}resourcepacks')
      ..createSync(recursive: true);
    const pack = 'MC模组工坊_整合包汉化包.zip';
    File('${rp.path}$sep$pack').writeAsBytesSync(const [1, 2, 3]);
    final options = File('${gameDir.path}${sep}options.txt')
      ..writeAsStringSync('fullscreen:false\nresourcePacks:["vanilla"]\n');

    late _FakeProcess fake;
    final runner = GameRunner(
      startProcess: (
        String executable,
        List<String> arguments, {
        required String workingDirectory,
        required Map<String, String> environment,
      }) async {
        // 进程启动那一刻，options.txt 必须已经写好。
        expect(
          options.readAsStringSync(),
          contains('file/$pack'),
          reason: '游戏读取前必须已启用汉化包',
        );
        fake = _FakeProcess();
        return fake;
      },
      terminateProcess: (_) async => true,
    );
    addTearDown(runner.dispose);

    await runner.launch(_plan(gameDir.path));

    expect(options.readAsStringSync(), contains('file/$pack'));
    expect(options.readAsStringSync(), contains('fullscreen:false'));
    expect(
      runner.lines.any((l) => l.contains('已自动启用汉化资源包')),
      isTrue,
      reason: '日志要让用户看到启动器替他补了这一步',
    );
    fake.dispose();
  });
}
