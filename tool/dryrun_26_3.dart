/// 联机测试用：不启动游戏，只把 26.3 的启动计划打出来看缺什么。
///
/// 用法：dart run tool/dryrun_26_3.dart [游戏根] [版本id] [java.exe]
library;

import 'dart:io';

import 'package:mc_localizer_flutter/launcher/launch_plan.dart';

Future<void> main(List<String> args) async {
  final mcDir = args.isNotEmpty ? args[0] : r'D:\MC 模组工坊\.minecraft';
  final versionId = args.length > 1 ? args[1] : '26.3';
  final java = args.length > 2
      ? args[2]
      : r'D:\MC 模组工坊\userdata\java\jdk-25\jdk-25.0.5.1+2\bin\java.exe';

  final plan = buildLaunchPlan(
    LaunchSettings(
      minecraftDir: mcDir,
      versionId: versionId,
      username: 'Steve',
      javaPath: java,
      javaMajor: 25,
      maxMemoryMb: 4096,
      minMemoryMb: 2048,
      gameDirectory: mcDir,
    ),
  );

  print('=== 启动计划 $versionId ===');
  print('ready=${plan.ready}');
  print('主类=${plan.mainClass}');
  print('工作目录=${plan.workingDir}');
  print('jvm 参数 ${plan.jvmArgs.length} 项，游戏参数 ${plan.gameArgs.length} 项');
  print('natives 需解压 ${plan.nativeExtractions.length} 个');
  print('warnings=${plan.warnings}');
  print('missing=${plan.missingFiles.length}');
  for (final m in plan.missingFiles.take(20)) {
    print('  ! $m');
  }

  // 关键参数抽查：内存、assets、launcher 标识、quickPlay。
  for (final a in plan.jvmArgs) {
    if (a.startsWith('-Xmx') || a.startsWith('-Xms') || a.contains('assets')) {
      print('jvm> $a');
    }
  }
  final gi = plan.gameArgs;
  for (var i = 0; i < gi.length; i++) {
    if (gi[i] == '--assetsDir' ||
        gi[i] == '--assetIndex' ||
        gi[i] == '--username' ||
        gi[i] == '--version') {
      print('game> ${gi[i]} ${i + 1 < gi.length ? gi[i + 1] : ''}');
    }
  }
  print('java 存在=${File(java).existsSync()}');
}
