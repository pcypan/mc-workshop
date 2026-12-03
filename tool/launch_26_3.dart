/// 联机测试用：用 26.3 启动一次游戏，验证能否走到主界面。
///
/// 用法：dart run tool/launch_26_3.dart [秒数] [用户名]
/// 到点自动结束进程，退出码与关键日志一并打印。
library;

import 'dart:async';
import 'dart:io';

import 'package:mc_localizer_flutter/launcher/game_process.dart';
import 'package:mc_localizer_flutter/launcher/launch_plan.dart';

Future<void> main(List<String> args) async {
  const mcDir = r'D:\MC 模组工坊\.minecraft';
  const java =
      r'D:\MC 模组工坊\userdata\java\jdk-25\jdk-25.0.5.1+2\bin\java.exe';
  final seconds = args.isNotEmpty ? int.tryParse(args[0]) ?? 60 : 60;
  final user = args.length > 1 ? args[1] : 'Steve';

  final plan = buildLaunchPlan(
    LaunchSettings(
      minecraftDir: mcDir,
      versionId: '26.3',
      username: user,
      javaPath: java,
      javaMajor: 25,
      maxMemoryMb: 4096,
      minMemoryMb: 2048,
      gameDirectory: mcDir,
      width: 1280,
      height: 720,
    ),
  );
  print('ready=${plan.ready} missing=${plan.missingFiles.length}');

  final runner = GameRunner();
  var reachedMenu = false;
  var sawRunning = false;
  final sub = runner.output.listen((line) {
    if (line.contains('[启动器] 已进入游戏主界面')) reachedMenu = true;
    if (line.contains('Setting user:') ||
        line.contains('Backend library:') ||
        line.contains('Loading Minecraft') ||
        line.contains('OpenAL') ||
        line.contains('Narrator') ||
        line.contains('Sound engine') ||
        line.contains('Stopping!') ||
        line.contains('Exception') ||
        line.contains('ERROR') ||
        line.contains('Caused by')) {
      print(line.length > 300 ? '${line.substring(0, 300)}…' : line);
    }
  });
  final phaseSub = runner.phases.listen((p) {
    print('[phase] ${p.label}');
    if (p == GamePhase.running) sawRunning = true;
  });

  final timer = Timer(Duration(seconds: seconds), () async {
    print('[test] 到点，结束游戏进程');
    await runner.stop();
  });

  final result = await runner.launch(plan);
  timer.cancel();
  await sub.cancel();
  await phaseSub.cancel();

  print('--- 结果 ---');
  print('exitCode=${result.exitCode} crashed=${result.crashed} '
      'stopped=${result.stoppedByUser} 时长=${result.duration.inSeconds}s');
  print('进入运行阶段=$sawRunning 见到主界面=$reachedMenu');
  print('日志尾部:');
  final tail = result.tail.split('\n');
  for (final l in tail.skip(tail.length > 25 ? tail.length - 25 : 0)) {
    print('  $l');
  }
  exit(0);
}
