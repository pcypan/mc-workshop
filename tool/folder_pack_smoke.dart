// 验证「文件夹形态资源包」是否真的被游戏加载。
//
// 与 launch_smoke.dart 的差别：这里显式做版本隔离（gameDirectory = 实例目录），
// 所以游戏读的是 versions/<id>/options.txt 与 versions/<id>/resourcepacks/，
// 并且只等一行日志：`Reloading ResourceManager: ...`——它会把本次实际加载的
// 资源包 id 全列出来，`file/mcworkshop_zh` 在不在列表里就是结论。
//
// 用法：dart run tool/folder_pack_smoke.dart [mcDir] [实例 id] [超时秒数]
// 退出码：0 = 命中且列表含目标包；3 = 命中但列表里没有；5 = 超时；4 = 启动失败。
import 'dart:async';
import 'dart:io';

import 'package:mc_localizer_flutter/launcher/game_process.dart';
import 'package:mc_localizer_flutter/launcher/instance.dart';
import 'package:mc_localizer_flutter/launcher/java_runtime.dart';
import 'package:mc_localizer_flutter/launcher/launch_plan.dart';

Future<void> main(List<String> args) async {
  final mcDir = args.isNotEmpty ? args[0] : r'D:\MCWorkshop\.minecraft';
  final wanted = args.length > 1 ? args[1] : '';
  final timeout = args.length > 2 ? (int.tryParse(args[2]) ?? 200) : 200;
  final instances = scanInstances(mcDir);
  if (instances.isEmpty) {
    stderr.writeln('没有实例：$mcDir');
    exit(2);
  }
  stdout.writeln('[tool] 扫描到 ${instances.length} 个实例：');
  for (final e in instances) {
    final sep0 = Platform.pathSeparator;
    final hasJson =
        File('$mcDir${sep0}versions${sep0}${e.id}${sep0}${e.id}.json').existsSync();
    stdout.writeln('  - ${e.id}  javaMajor=${e.javaMajor}  json=$hasJson'
        '  launchable=${e.launchable}');
  }
  final matched = instances.where((e) => e.id == wanted).toList();
  if (wanted.isNotEmpty && matched.isEmpty) {
    stderr.writeln('找不到实例 id：$wanted');
    exit(2);
  }
  final inst = matched.isNotEmpty ? matched.first : instances.first;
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

  final sep = Platform.pathSeparator;
  final instanceDir = '$mcDir${sep}versions$sep${inst.id}';
  final plan = buildLaunchPlan(
    LaunchSettings(
      minecraftDir: mcDir,
      versionId: inst.id,
      username: 'Steve',
      javaPath: java.path,
      maxMemoryMb: 4096,
      // 这个机器上的实例是「自包含包根」：根目录本身就是游戏目录
      // （options.txt / resourcepacks 都在根），所以 gameDirectory = mcDir。
      gameDirectory: mcDir,
    ),
  );
  stdout.writeln('[tool] 实例=${inst.id} Java=${java.path}');
  stdout.writeln('[tool] 工作目录=${plan.workingDir} 版本目录=$instanceDir '
      '缺文件=${plan.missingFiles.length}');
  if (!plan.ready) {
    for (final m in plan.missingFiles.take(10)) {
      stdout.writeln('[tool] MISS $m');
    }
    exit(4);
  }

  final runner = GameRunner();
  String? reloadLine;
  runner.output.listen((line) {
    if (line.contains('Reloading ResourceManager')) {
      reloadLine ??= line;
      stdout.writeln('[LOG] $line');
    }
  });

  final resultFuture = runner.launch(plan);
  final deadline = DateTime.now().add(Duration(seconds: timeout));
  while (DateTime.now().isBefore(deadline)) {
    await Future<void>.delayed(const Duration(milliseconds: 500));
    if (reloadLine != null) break;
    if (!runner.running) break;
  }

  final hasFolderPack =
      reloadLine != null && reloadLine!.contains('file/mcworkshop_zh');
  if (reloadLine != null) {
    stdout.writeln('\n[tool] 命中 Reloading ResourceManager');
    stdout.writeln('[tool] 列表含 file/mcworkshop_zh：$hasFolderPack');
  } else {
    stdout.writeln('\n[tool] ${timeout}s 内没等到 Reloading ResourceManager');
  }

  // 资源管理器刚 reload，退出前留一点时间让方块/语言表落定，避免写了半截日志。
  await Future<void>.delayed(const Duration(seconds: 3));
  if (runner.running) await runner.stop();
  await resultFuture.timeout(
    const Duration(seconds: 90),
    onTimeout: () => const GameResult(
      exitCode: -99,
      duration: Duration.zero,
      crashed: true,
      crashReportPath: null,
      tail: '等待进程退出超时',
    ),
  );
  runner.dispose();
  if (reloadLine == null) exit(5);
  exit(hasFolderPack ? 0 : 3);
}
