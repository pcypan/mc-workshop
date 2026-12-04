/// 联机测试 harness（工坊侧 / 房客）。
///
/// 目标：完全绕开工坊 GUI，用脚本走完「加入通用房间 → 发现陶瓦联机中心 →
/// 读到 LAN 游戏端口 → 用新代码启动 26.3 联机客户端 → 采集日志判定」。
///
/// 用法：
///   dart run tool/mp_harness_workshop.dart [房间码] [等待秒数]
/// 默认房间码 U/PTKB-W281-NWCH-8RX5（陶瓦 26.3 测试大厅）。
///
/// 判定特征取自陶瓦服务端真实日志：
///   成功：Steve[...] logged in with entity id ...  且 60s 内无 lost connection
///   失败：Failed to verify Services signature / Invalid signature for profile public key
library;

import 'dart:async';
import 'dart:io';

import 'package:mc_localizer_flutter/core/easytier_service.dart';
import 'package:mc_localizer_flutter/core/scaffolding.dart';
import 'package:mc_localizer_flutter/launcher/game_process.dart';
import 'package:mc_localizer_flutter/launcher/launch_plan.dart';

const _defaultRoom = 'U/PTKB-W281-NWCH-8RX5';
const _mcDir = r'D:\MC 模组工坊\.minecraft';
const _dataDir = r'D:\MC 模组工坊\userdata';
const _java =
    r'D:\MC 模组工坊\userdata\java\jdk-25\jdk-25.0.5.1+2\bin\java.exe';
// 独立 RPC 端口，避免与残留 easytier-core（15888）冲突。
const _rpc = '127.0.0.1:15988';

void _log(String s) => stdout.writeln('[harness] $s');

Future<void> main(List<String> args) async {
  final roomCode = args.isNotEmpty ? args[0] : _defaultRoom;
  final waitSeconds = args.length > 1 ? int.tryParse(args[1]) ?? 120 : 120;

  final room = ScaffoldingRoom.decode(roomCode);
  if (room == null) {
    stderr.writeln('房间码无效：$roomCode');
    exit(2);
  }
  _log('房间码=$roomCode 网络=${room.networkName} 密钥=${room.networkSecret}');

  // ---- 1) EasyTier 入网 ----
  final repo = EasyTierBinaryRepo(_dataDir,
      runRoot: easyTierRunRoot(dataDir: _dataDir));
  final state = repo.inspect();
  if (!state.ready) {
    stderr.writeln('EasyTier 未就绪：${state.detail}');
    exit(3);
  }
  _log('EasyTier=${state.version} @ ${state.directory}');

  final controller = EasyTierController(repo);
  final etRoom = RoomCode(
    networkName: room.networkName,
    networkSecret: room.networkSecret,
    gamePort: 0,
    // 用已验证可用的陶瓦节点，避免 public.easytier.cn 的 NXDomain。
    nodes: kEasyTierDefaultNodes,
  );

  int? centerIp;
  int? gamePort;
  try {
    _log('启动 easytier-core（RPC $_rpc）…');
    await controller.start(room: etRoom, rpcPortal: _rpc);
    _log('EasyTier 已启动，等待联机中心 peer…');

    // ---- 2) 发现联机中心 ----
    final deadline = DateTime.now().add(Duration(seconds: 60));
    while (DateTime.now().isBefore(deadline)) {
      final peers = await controller.peers();
      EasyTierPeerInfo? center;
      for (final p in peers) {
        final port = parseScaffoldingCenterPort(p.hostname);
        if (port != null && p.ipv4.isNotEmpty) {
          center = p;
          gamePort = port;
          break;
        }
      }
      if (center != null) {
        centerIp = _ipToInt(center.ipv4);
        final client = ScaffoldingClient(center.ipv4, gamePort!);
        try {
          final actualPort = await client.serverPort();
          if (actualPort > 0) gamePort = actualPort;
          _log('发现联机中心 ${center.ipv4}:${center.hostname} → 游戏端口 $gamePort');
        } on ScaffoldingException catch (e) {
          _log('联机中心查询失败（沿用 hostname 端口）：$e');
        }
        break;
      }
      await Future.delayed(const Duration(seconds: 2));
    }
  } finally {
    // EasyTier core 是提权进程，harness 结束后交由 UI 侧统一回收。
  }

  if (centerIp == null || gamePort == null || gamePort == 0) {
    stderr.writeln('[harness] 未发现联机中心，测试终止');
    await controller.stop();
    exit(4);
  }

  final centerHost = _intToIp(centerIp);
  final joinAddress = '$centerHost:$gamePort';
  _log('加入地址=$joinAddress');

  // ---- 3) 用新代码生成联机启动计划 ----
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
      // 关键：带 joinAddress 会让 buildLaunchPlan 自动禁用皮肤注入、
      // 强制 userType=legacy，规避 MC 26.x profile public key 校验。
      joinAddress: joinAddress,
      // 模拟用户配置了皮肤，验证联机时确实被禁用。
      skinJarPath: r'D:\MC 模组工坊\userdata\authlib\authlib-injector-1.2.8.jar',
      skinApiRoot: 'http://127.0.0.1:63985',
    ),
  );
  _log('ready=${plan.ready} missing=${plan.missingFiles.length}');
  // classpath 里本来就含 MC 自带的 authlib jar，只看 -javaagent: 前缀。
  final hasAgent = plan.jvmArgs.any((a) => a.startsWith('-javaagent:'));
  final legacyOk = plan.warnings.any((w) => w.contains('关闭离线皮肤注入'));
  _log('注入agent=$hasAgent legacy约束=$legacyOk');
  if (hasAgent || !legacyOk) {
    stderr.writeln('[harness] 联机计划不满足 legacy 约束，测试终止');
    await controller.stop();
    exit(5);
  }
  _log('游戏参数尾部=${plan.gameArgs.skip(plan.gameArgs.length - 6).join(' ')}');

  // ---- 4) 启动并采集日志 ----
  final runner = GameRunner();
  var joined = false;
  var kicked = false;
  var kickReason = '';
  final seen = <String>[];
  final sub = runner.output.listen((line) {
    seen.add(line);
    if (line.contains('logged in with entity id')) joined = true;
    if (line.contains('Invalid signature for profile public key') ||
        line.contains('Failed to verify Services signature') ||
        line.contains('lost connection')) {
      kicked = true;
      if (kickReason.isEmpty) kickReason = line;
    }
  });

  final result = await runner.launch(plan).timeout(
    Duration(seconds: waitSeconds),
    onTimeout: () async {
      _log('超时 ${waitSeconds}s，结束游戏');
      await runner.stop();
      return GameResult(
        exitCode: -1,
        tail: '',
        crashed: false,
        crashReportPath: null,
        stoppedByUser: true,
        duration: Duration(seconds: waitSeconds),
      );
    },
  );
  await sub.cancel();
  await controller.stop();

  // ---- 5) 结论 ----
  _log('--- 结果 ---');
  _log('exitCode=${result.exitCode} crashed=${result.crashed} '
      'stopped=${result.stoppedByUser} 时长=${result.duration.inSeconds}s');
  _log('见到登录=$joined 见到踢出=$kicked');
  if (kicked) _log('踢出原因=$kickReason');
  final tail = result.tail.split('\n');
  for (final l in tail.skip(tail.length > 20 ? tail.length - 20 : 0)) {
    _log('  $l');
  }
  if (joined && !kicked) {
    _log('结论：✅ 联机成功（进入世界且未被踢）');
    exit(0);
  }
  _log('结论：❌ 联机失败');
  exit(1);
}

int _ipToInt(String ip) {
  final parts = ip.split('.');
  if (parts.length != 4) return 0;
  var v = 0;
  for (final p in parts) {
    v = (v << 8) | (int.tryParse(p) ?? 0);
  }
  return v;
}

String _intToIp(int v) =>
    '${(v >> 24) & 0xff}.${(v >> 16) & 0xff}.${(v >> 8) & 0xff}.${v & 0xff}';
