/// 联机测试 harness（陶瓦 / PCL Proto 侧 · 房主）。
///
/// 目标：把房主侧状态收敛成「可自检、可重建」的脚本，避免脆弱的 GUI 点击。
/// 本 harness 只做三件事：
///   1. 自检世界难度是否为 peaceful（MC 26.x 的 difficulty 是字符串，存档里）
///   2. 自检 MC 主机进程存活、LAN 是否已发布、端口是多少
///   3. 自检 EasyTier 联机中心 peer 是否已广播 scaffolding-mc-server-*
///
/// LAN 发布在 MC 26.x 里是运行时状态（存档不持久化），且只能通过游戏内
/// World Options → Multiplayer → Lan: ON 开启。harness 检测到未发布时给出
/// 精确指引；一旦发布，会锁定端口并报告给工坊侧 harness。
///
/// 用法：
///   dart run tool/mp_harness_terracotta.dart [房间码]
library;

import 'dart:io';
import 'dart:convert' show utf8;

import 'package:mc_localizer_flutter/core/easytier_service.dart';
import 'package:mc_localizer_flutter/core/scaffolding.dart';

const _defaultRoom = 'U/PTKB-W281-NWCH-8RX5';
const _instanceDir =
    r'E:\mc_localizer_flutter\Output\terracotta_test\pclproto\PCL.Proto_0.11.3_windows_x64\.minecraft\versions\26.3';
const _dataDir = r'D:\MC 模组工坊\userdata';

void _log(String s) => stdout.writeln('[terracotta] $s');

Future<void> main(List<String> args) async {
  final roomCode = args.isNotEmpty ? args[0] : _defaultRoom;
  final room = ScaffoldingRoom.decode(roomCode);
  if (room == null) {
    stderr.writeln('房间码无效：$roomCode');
    exit(2);
  }

  var ok = true;

  // ---- 1) 世界难度 ----
  final level = File('$_instanceDir${Platform.pathSeparator}saves'
      '${Platform.pathSeparator}New World${Platform.pathSeparator}level.dat');
  if (!level.existsSync()) {
    _log('❌ 世界存档不存在：${level.path}');
    ok = false;
  } else {
    // level.dat 是 gzip 压缩的 NBT；difficulty 现在是明文字符串。
    // 先 gzip 解压再用 UTF-8 宽松解码，避免引入完整 NBT 依赖。
    final raw = level.readAsBytesSync();
    String text;
    try {
      final inflated = gzip.decode(raw);
      text = utf8.decode(inflated, allowMalformed: true);
    } catch (_) {
      text = String.fromCharCodes(raw);
    }
    final peaceful = text.contains('peaceful');
    final normal = text.contains('normal');
    if (peaceful) {
      _log('✅ 世界难度=peaceful（主机不会因挂机死亡）');
    } else if (normal) {
      _log('❌ 世界难度=normal，主机可能反复死亡；请用 NBT 改为 peaceful');
      ok = false;
    } else {
      _log('⚠️  无法从 level.dat 判定难度，请进游戏 World Options 确认');
    }
  }

  // ---- 2) MC 主机进程 + LAN 端口 ----
  final latestLog =
      File('$_instanceDir${Platform.pathSeparator}logs${Platform.pathSeparator}latest.log');
  if (!latestLog.existsSync()) {
    _log('❌ 找不到 MC 日志：${latestLog.path}');
    ok = false;
  } else {
    final lines = await latestLog.readAsLines();
    // 取最后一次 LAN 发布记录（如果之后有 Stopping server 则视为已失效）。
    int? lanPort;
    var lanLine = -1;
    var lastStop = -1;
    for (var i = 0; i < lines.length; i++) {
      final l = lines[i];
      final m = RegExp(r'Published LAN server on port (\d+)').firstMatch(l);
      if (m != null) {
        lanPort = int.tryParse(m.group(1) ?? '');
        lanLine = i;
      }
      if (l.contains('Stopping server') || l.contains('Stopping singleplayer server')) {
        lastStop = i;
      }
    }
    if (lanPort != null && lanLine > lastStop) {
      _log('✅ 主机 LAN 已发布，端口 $lanPort');
      _log('   房主进房后大厅游戏端口应为 $lanPort');
    } else {
      _log('❌ 主机 LAN 未发布（或已随世界关闭失效）');
      _log('   操作：进世界 → Esc → World Options → Multiplayer → Lan: ON');
      _log('   MC 26.x 不再在暂停菜单提供「Open to LAN」，必须在 World Options 里开');
      ok = false;
    }
  }

  // ---- 3) EasyTier 联机中心 ----
  final repo = EasyTierBinaryRepo(_dataDir,
      runRoot: easyTierRunRoot(dataDir: _dataDir));
  final state = repo.inspect();
  _log('EasyTier 组件：${state.ready ? state.version : state.detail}');
  final controller = EasyTierController(repo);
  final peers = await controller.peers();
  EasyTierPeerInfo? center;
  for (final p in peers) {
    if (parseScaffoldingCenterPort(p.hostname) != null) {
      center = p;
      break;
    }
  }
  if (center != null) {
    final port = parseScaffoldingCenterPort(center.hostname);
    _log('✅ 联机中心 peer 在线：${center.hostname} @ ${center.ipv4} → 游戏端口 $port');
    _log('   房间码=$roomCode 网络=${room.networkName}');
  } else {
    _log('❌ 未发现联机中心 peer（scaffolding-mc-server-*）');
    _log('   操作：确认 PCL Proto 大厅已重建且 MC 实例仍在联机中');
    ok = false;
  }

  _log(ok ? '房主侧自检通过 ✅' : '房主侧自检未通过 ❌');
  exit(ok ? 0 : 1);
}
