/// 联机测试 harness（脚本化房主 · 替代 PCL 大厅）。
///
/// PCL Proto 的「创建大厅」只能 GUI 操作且房间码随机，无法固定成
/// U/PTKB-W281-NWCH-8RX5。本 harness 用工坊已有的 ScaffoldingServer +
/// EasyTier core，按通用房间码对应的固定网络起一个完全兼容陶瓦协议的房主侧：
///   - EasyTier 网络名/密钥由 U/ 码直接映射（与陶瓦/HMCL/PCL CE 一致）
///   - hostname = scaffolding-mc-server-{游戏端口}，工坊/陶瓦房客都能发现
///   - TCP 联机中心返回游戏端口 52642（陶瓦 MC 世界已对 LAN 开放）
///
/// 配合 mp_harness_workshop.dart 跑完整链路：
///   终端 A: dart run tool/mp_harness_host.dart U/PTKB-W281-NWCH-8RX5 52642
///   终端 B: dart run tool/mp_harness_workshop.dart U/PTKB-W281-NWCH-8RX5
///
/// 前置条件：陶瓦 MC 26.3 世界已对 LAN 开放（mp_harness_terracotta.dart 自检）。
library;

import 'dart:async';
import 'dart:io';

import 'package:mc_localizer_flutter/core/easytier_service.dart';
import 'package:mc_localizer_flutter/core/scaffolding.dart';

const _defaultRoom = 'U/PTKB-W281-NWCH-8RX5';
const _defaultPort = 52642;
const _dataDir = r'D:\MC 模组工坊\userdata';
const _rpc = '127.0.0.1:15989';

void _log(String s) => stdout.writeln('[host] $s');

Future<void> main(List<String> args) async {
  final roomCode = args.isNotEmpty ? args[0] : _defaultRoom;
  final gamePort = args.length > 1 ? int.tryParse(args[1]) ?? _defaultPort : _defaultPort;
  final room = ScaffoldingRoom.decode(roomCode);
  if (room == null) {
    stderr.writeln('房间码无效：$roomCode');
    exit(2);
  }

  // ---- 1) 先起 Scaffolding 联机中心，拿到它监听的 TCP 端口 ----
  // 注意顺序：hostname 里写的是「联机中心端口」，不是游戏端口。
  // 工坊开房源码 easytier_panel.dart 也是这个顺序：
  //   centerPort = await server.start(); hostname = 'scaffolding-mc-server-$centerPort'
  final center = ScaffoldingServer(hostName: 'fengchuan', vendor: 'PCL.Proto');
  final centerPort = await center.start();
  center.setGamePort(gamePort);
  _log('联机中心已监听 0.0.0.0:$centerPort → 游戏端口 $gamePort');

  // ---- 2) EasyTier core：加入通用房间，用联机中心端口广播 hostname ----
  final repo = EasyTierBinaryRepo(_dataDir,
      runRoot: easyTierRunRoot(dataDir: _dataDir));
  final state = repo.inspect();
  if (!state.ready) {
    stderr.writeln('EasyTier 未就绪：${state.detail}');
    exit(3);
  }
  final controller = EasyTierController(repo);
  final etRoom = RoomCode(
    networkName: room.networkName,
    networkSecret: room.networkSecret,
    gamePort: gamePort,
    nodes: kEasyTierDefaultNodes,
  );
  final hostname = 'scaffolding-mc-server-$centerPort';
  _log('启动 EasyTier：网络=${room.networkName} 密钥=${room.networkSecret} hostname=$hostname');
  await controller.start(
    room: etRoom,
    rpcPortal: _rpc,
    hostname: hostname,
  );
  _log('EasyTier core 已启动（RPC $_rpc）');
  _log('房间码=$roomCode  联机中心端口=$centerPort  游戏端口=$gamePort');
  _log('房客现在可以运行 mp_harness_workshop.dart 加入');

  // ---- 3) 保持运行，定期报告 peer ----
  final timer = Timer.periodic(const Duration(seconds: 15), (_) async {
    final peers = await controller.peers();
    final mine = peers.where((p) => p.hostname.contains('scaffolding-mc-server')).toList();
    _log('peer 数=${peers.length} 联机中心=${mine.length}');
    for (final p in peers) {
      _log('  ${p.ipv4}  ${p.hostname.isEmpty ? "(无 hostname)" : p.hostname}');
    }
  });

  // Ctrl+C 优雅退出。
  final sigint = ProcessSignal.sigint.watch().listen((_) async {
    _log('收到退出信号，清理…');
    timer.cancel();
    await center.stop();
    await controller.stop();
    exit(0);
  });

  await Future.delayed(const Duration(hours: 2));
  await sigint.cancel();
}
