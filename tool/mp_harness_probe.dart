/// 诊断 harness：完全复刻陶瓦 PCL Proto 的成功认证参数连 LAN 世界。
/// 用途：定位工坊客户端连 26.x LAN 报 Invalid session 的根因。
/// 用陶瓦 fengchuan 的 uuid/token/versionType（无 agent），如果能进，
/// 说明问题在工坊生成的值；如果也进不去，说明 26.x 服务端按值校验 session。
library;

import 'dart:async';
import 'dart:io';

import 'package:mc_localizer_flutter/launcher/game_process.dart';
import 'package:mc_localizer_flutter/launcher/launch_plan.dart';

const _mcDir = r'D:\MC 模组工坊\.minecraft';
const _java =
    r'D:\MC 模组工坊\userdata\java\jdk-25\jdk-25.0.5.1+2\bin\java.exe';

void _log(String s) => stdout.writeln('[probe] $s');

Future<void> main(List<String> args) async {
  final addr = args.isNotEmpty ? args[0] : '127.0.0.1:52642';
  final wait = args.length > 1 ? int.tryParse(args[1]) ?? 55 : 55;

  final plan = buildLaunchPlan(
    LaunchSettings(
      minecraftDir: _mcDir,
      versionId: '26.3',
      username: 'Steve',
      javaPath: _java,
      javaMajor: 25,
      maxMemoryMb: 4096,
      minMemoryMb: 2048,
      gameDirectory: _mcDir,
      width: 1280,
      height: 720,
      joinAddress: addr,
      // 无皮肤注入：纯离线，与陶瓦一致。
    ),
  );
  final g = plan.gameArgs;
  // 诊断：保留工坊 Steve 的 uuid/token（已是合法 32 位 hex），
  // 只把 versionType 从 release 改成 PCL.Proto，验证是否为唯一变量。
  final patched = <String>[];
  for (var i = 0; i < g.length; i++) {
    final a = g[i];
    if (a == '--versionType' && i + 1 < g.length) {
      patched.add(a);
      patched.add('PCL.Proto');
      i++;
    } else {
      patched.add(a);
    }
  }
  final finalPlan = LaunchPlan(
    javaPath: plan.javaPath,
    jvmArgs: plan.jvmArgs,
    mainClass: plan.mainClass,
    gameArgs: patched,
    workingDir: plan.workingDir,
    meta: plan.meta,
    missingFiles: plan.missingFiles,
    warnings: plan.warnings,
    nativeExtractions: plan.nativeExtractions,
  );
  _log('参数=${patched.join(' ')}');

  final runner = GameRunner();
  var joined = false;
  var kicked = '';
  final sub = runner.output.listen((line) {
    if (line.contains('logged in with entity id')) joined = true;
    if (line.contains('Invalid session') ||
        line.contains('Invalid signature') ||
        line.contains('lost connection')) {
      kicked = line;
    }
  });
  final r = await runner.launch(finalPlan).timeout(
    Duration(seconds: wait),
    onTimeout: () async {
      await runner.stop();
      return GameResult(
        exitCode: -1,
        duration: Duration(seconds: wait),
        crashed: false,
        crashReportPath: null,
        tail: '',
        stoppedByUser: true,
      );
    },
  );
  await sub.cancel();
  _log('结果 joined=$joined kicked=$kicked exit=${r.exitCode}');
  _log('结论: ${joined && kicked.isEmpty ? "✅ 陶瓦参数能进" : "❌ 陶瓦参数也进不去"}');
  exit(joined && kicked.isEmpty ? 0 : 1);
}
