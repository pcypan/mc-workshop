/// 联机测试 harness（最小闭环 · 验证 profile key 假设）。
///
/// 不依赖 EasyTier / PCL 大厅，直接让工坊 26.3 客户端连本机陶瓦 LAN 世界
/// （127.0.0.1:52642）。目的只有一个：验证「联机保留 agent 过 session 校验 +
/// profileKey=disabled 关闭假签名」能否让工坊客户端进入 MC 26.x LAN 世界，
/// 既不 `Invalid session` 卡登录，也不被 `Invalid signature for profile
/// public key` 踢出。
///
/// 前置：陶瓦 MC 26.3 世界已对 LAN 开放（mp_harness_terracotta.dart 自检通过）。
///
/// 用法：dart run tool/mp_harness_direct.dart [地址] [观察秒数]
library;

import 'dart:async';
import 'dart:io';

import 'package:mc_localizer_flutter/launcher/game_process.dart';
import 'package:mc_localizer_flutter/launcher/launch_plan.dart';
import 'package:mc_localizer_flutter/launcher/skin_service.dart';

const _defaultAddr = '127.0.0.1:52642';
const _mcDir = r'D:\MC 模组工坊\.minecraft';
const _dataDir = r'D:\MC 模组工坊\userdata';
const _java =
    r'D:\MC 模组工坊\userdata\java\jdk-25\jdk-25.0.5.1+2\bin\java.exe';

void _log(String s) => stdout.writeln('[direct] $s');

Future<void> main(List<String> args) async {
  final addr = args.isNotEmpty ? args[0] : _defaultAddr;
  final waitSeconds = args.length > 1 ? int.tryParse(args[1]) ?? 90 : 90;

  // agent 需要真实可用的 Yggdrasil 认证源，否则 metadata 拉取失败直接崩溃。
  // 临时起本地皮肤服务（随机端口），与 GUI 启动路径一致。
  final skinServer = LocalYggdrasilServer(
    username: 'Steve',
    library: SkinLibrary.shared(_dataDir),
  );
  final apiRoot = await skinServer.start();
  _log('本地皮肤服务=$apiRoot');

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
      // 故意配置皮肤，验证联机时确实被禁用。
      skinJarPath: r'D:\MC 模组工坊\userdata\authlib\authlib-injector-1.2.8.jar',
      skinApiRoot: apiRoot,
    ),
  );
  _log('ready=${plan.ready} missing=${plan.missingFiles.length}');
  // 注意：classpath 里本来就有 MC 自带的 com.mojang/authlib-10.0.77.jar，
  // 不能用 contains('authlib') 判断注入；只看 -javaagent: 前缀。
  final hasAgent = plan.jvmArgs.any((a) => a.startsWith('-javaagent:'));
  final pkDisabled = plan.jvmArgs.contains('-Dauthlibinjector.profileKey=disabled');
  _log('注入agent=$hasAgent profileKey禁用=$pkDisabled');
  _log('完整gameArgs=${plan.gameArgs.join(' ')}');
  // 实测：quickPlay 直连必须有 agent 才能过 session 校验完成登录；但同时要用
  // 官方开关 profileKey=disabled 关掉消息签名密钥对，避免 agent 塞 1 字节假签名
  // 被原版 LAN 服务端拒绝。二者缺一不可。
  if (!hasAgent || !pkDisabled) {
    stderr.writeln('[direct] 联机计划需「有 agent + profileKey=disabled」，测试终止');
    exit(2);
  }

  final runner = GameRunner();
  var connected = false;
  var joined = false;
  var kicked = false;
  var reason = '';
  final seen = <String>[];
  final sub = runner.output.listen((line) {
    seen.add(line);
    if (line.contains('Connecting to') || line.contains('Connecting')) {
      connected = true;
    }
    if (line.contains('logged in with entity id')) joined = true;
    if (line.contains('Invalid signature for profile public key') ||
        line.contains('Failed to verify Services signature') ||
        line.contains('Invalid session') ||
        line.contains('lost connection') ||
        line.contains('Connection Lost')) {
      kicked = true;
      if (reason.isEmpty) reason = line;
    }
  });

  _log('启动客户端，观察 ${waitSeconds}s…');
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

  _log('--- 结果 ---');
  _log('exitCode=${result.exitCode} crashed=${result.crashed} 时长=${result.duration.inSeconds}s');
  _log('尝试连接=$connected 见到登录=$joined 见到踢出=$kicked');
  if (reason.isNotEmpty) _log('原因=$reason');
  // 超时回调返回的是空 tail，真实日志在 seen / runner.lines 里。
  final source = seen.isEmpty ? runner.lines : seen;
  _log('--- 客户端日志（共 ${source.length} 行，末 45 行原文）---');
  for (final l in source.skip(source.length > 45 ? source.length - 45 : 0)) {
    _log('  $l');
  }
  await skinServer.stop();
  if (joined && !kicked) {
    _log('结论：✅ 方案成立 — agent 过 session + profileKey=disabled 关闭假签名，能进 MC 26.x LAN 世界');
    exit(0);
  }
  _log('结论：❌ 仍失败 — 需进一步处理 profile key / session');
  exit(1);
}
