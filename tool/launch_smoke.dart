// 实机启动冒烟测试：真的把 Minecraft 拉起来，确认能进主菜单后自动结束。
//
// 用法：dart run tool/launch_smoke.dart [.minecraft 目录] [实例 id] [超时秒数]
// 退出码：0 = 成功进主菜单并正常结束；4 = 启动失败；5 = 超时。
//
// 注意：会真实弹出游戏窗口，跑完会 taskkill 掉自己启动的进程。
import 'dart:async';
import 'dart:io';

import 'package:mc_localizer_flutter/launcher/crash_analyzer.dart';
import 'package:mc_localizer_flutter/launcher/game_process.dart';
import 'package:mc_localizer_flutter/launcher/instance.dart';
import 'package:mc_localizer_flutter/launcher/java_runtime.dart';
import 'package:mc_localizer_flutter/launcher/launch_plan.dart';

Future<void> main(List<String> args) async {
  final mcDir = args.isNotEmpty ? args[0] : r'D:\PCL2\.minecraft';
  final instances = scanInstances(mcDir);
  if (instances.isEmpty) {
    stderr.writeln('没有实例');
    exit(2);
  }
  final inst = args.length > 1
      ? instances.firstWhere((e) => e.id == args[1])
      : instances.first;
  final timeout = args.length > 2 ? (int.tryParse(args[2]) ?? 180) : 180;

  final need = inst.javaMajor > 0 ? inst.javaMajor : 21;
  final all = await findJavaRuntimes(
    minecraftDir: mcDir,
    extraRoots: [
      '${Platform.environment['APPDATA']}/com.example/mc_localizer_flutter/java',
    ],
  );
  final java = pickJava(all, need);
  if (java == null) {
    stderr.writeln('没有满足 Java $need 的运行时');
    exit(3);
  }

  stdout.writeln('实例：${inst.id}');
  stdout.writeln('Java：${java.path} (${java.version})');
  final plan = buildLaunchPlan(
    LaunchSettings(
      minecraftDir: mcDir,
      versionId: inst.id,
      username: 'Steve',
      javaPath: java.path,
      maxMemoryMb: 4096,
    ),
  );
  stdout.writeln('主类：${plan.mainClass}');
  stdout.writeln('缺失文件：${plan.missingFiles.length}');
  if (!plan.ready) {
    for (final m in plan.missingFiles.take(10)) {
      stdout.writeln('  MISS $m');
    }
    exit(4);
  }

  final runner = GameRunner();
  var reachedMenu = false;
  var sawBackend = false;
  runner.output.listen((line) {
    stdout.writeln(line);
    if (line.contains('Backend library:')) sawBackend = true;
    if (line.contains('Sound engine started') ||
        line.contains('OpenAL initialized') ||
        line.contains('Narrator library')) {
      reachedMenu = true;
    }
  });

  final resultFuture = runner.launch(plan);
  final deadline = DateTime.now().add(Duration(seconds: timeout));
  while (DateTime.now().isBefore(deadline)) {
    await Future<void>.delayed(const Duration(milliseconds: 500));
    if (reachedMenu) break;
    if (!runner.running) break;
  }

  if (reachedMenu) {
    stdout.writeln('\n>>> 已进入主菜单，5 秒后结束游戏');
    await Future<void>.delayed(const Duration(seconds: 5));
    await runner.stop();
  } else if (runner.running) {
    stdout.writeln('\n>>> 超时 ${timeout}s 仍未进主菜单，结束游戏');
    await runner.stop();
  }

  final result = await resultFuture.timeout(
    const Duration(seconds: 60),
    onTimeout: () => const GameResult(
      exitCode: -99,
      duration: Duration.zero,
      crashed: true,
      crashReportPath: null,
      tail: '等待进程退出超时',
    ),
  );

  stdout.writeln('\n=== 结果 ===');
  stdout.writeln('进主菜单：$reachedMenu  LWJGL：$sawBackend');
  stdout.writeln('退出码：${result.exitCode}  崩溃：${result.crashed}'
      '  主动停止：${result.stoppedByUser}');
  if (result.crashReportPath != null) {
    stdout.writeln('崩溃报告：${result.crashReportPath}');
  }
  final diag = analyzeCrash(
    reportPath: result.crashReportPath,
    logTail: result.tail,
    exitCode: result.exitCode,
    userStopped: result.stoppedByUser,
  );
  stdout.writeln('诊断：${diag.headline}');
  for (final c in diag.causes) {
    stdout.writeln('  - ${c.title}');
    stdout.writeln('    ${c.suggestion}');
  }
  runner.dispose();
  exit(reachedMenu ? 0 : (result.crashed ? 4 : 5));
}
