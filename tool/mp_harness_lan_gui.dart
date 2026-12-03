/// 联机测试 harness（工坊侧 · LAN 发现 + GUI 加入）。
///
/// 背景：MC 26.x 反编译证实 quickPlay 直连写死 ServerData.Type.OTHER，
/// 正版验证失败即 disconnect；只有 LAN 广播发现列表点击加入才会构造
/// Type.LAN，验证失败只 warn 继续。本脚本把工坊客户端启动到主菜单
/// （带 agent 过 session + profileKey=disabled 关假签名），随后由桌面
/// 自动化进入多人列表、点击 LAN 世界完成加入。
///
/// 用法：dart run tool/mp_harness_lan_gui.dart [观察秒数]
library;

import 'dart:io';

import 'package:mc_localizer_flutter/launcher/game_process.dart';
import 'package:mc_localizer_flutter/launcher/launch_plan.dart';
import 'package:mc_localizer_flutter/launcher/skin_service.dart';

const _mcDir = r'D:/MC 模组工坊\.minecraft';
const _dataDir = r'D:/MC 模组工坊\userdata';
const _java =
    r'D:/MC 模组工坊\userdata\java\jdk-25\jdk-25.0.5.1+2\bin\java.exe';

void _log(String s) => stdout.writeln('[lan-gui] $s');

Future<void> main(List<String> args) async {
  final waitSeconds = args.isNotEmpty ? int.tryParse(args[0]) ?? 300 : 300;

  final skinServer = LocalYggdrasilServer(
    username: 'Steve',
    library: SkinLibrary.shared(_dataDir),
  );
  final apiRoot = await skinServer.start();
  _log('本地皮肤服务=$apiRoot');

  // 关键：不带 joinAddress → 停在主菜单，走 LAN 发现列表而非 quickPlay。
  // LAN 发现路径下【不注入 agent】——这是陶瓦能联机的关键：纯离线客户端不发
  // profile key 签名，原版 LAN 服务端跳过校验。agent 即使加 profileKey=disabled
  // 仍会由 ProfileKeyFilter 塞 1 字节假签名 AA==（实测 13:11 被踢）。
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
      skinJarPath: '',
      skinApiRoot: '',
    ),
    checkFiles: false,
  );
  final hasAgent = plan.jvmArgs.any((a) => a.startsWith('-javaagent:'));
  // quickPlayPath 占位符总在 gameArgs（joining=false 时值为空串），
  // 真正的连接参数是 --quickPlayMultiplayer，只检查它。
  final quickPlay = plan.gameArgs.contains('--quickPlayMultiplayer');
  _log('ready=${plan.ready} missing=${plan.missingFiles.length} '
      '注入agent=$hasAgent（应为 false） quickPlay参数=$quickPlay（应为 false）');
  if (hasAgent || quickPlay) {
    stderr.writeln('[lan-gui] 启动计划不符合预期，终止');
    await skinServer.stop();
    exit(2);
  }

  _log('启动客户端到主菜单，观察 ${waitSeconds}s（脚本不自动加入，等桌面自动化）');
  final runner = GameRunner();
  final seen = <String>[];
  final sub = runner.output.listen((line) => seen.add(line));
  final result = await runner.launch(plan).timeout(
    Duration(seconds: waitSeconds),
    onTimeout: () async {
      _log('超时，结束游戏');
      await runner.stop();
      return GameResult(
        exitCode: -1,
        duration: Duration(seconds: waitSeconds),
        crashed: false,
        crashReportPath: null,
        tail: '',
        stoppedByUser: true,
      );
    },
  );
  await sub.cancel();
  await skinServer.stop();

  final joined = seen.any((l) => l.contains('logged in with entity id'));
  final kicked = seen.any((l) => l.contains('Invalid signature') ||
      l.contains('lost connection') || l.contains('Connection Lost'));
  _log('--- 结果 ---');
  _log('exitCode=${result.exitCode} joined=$joined kicked=$kicked 日志${seen.length}行');
  for (final l in seen) {
    _log('  $l');
  }
}
