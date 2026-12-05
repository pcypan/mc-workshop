/// 联机测试统一 CLI（工坊侧 · harness 入口）。
///
/// 把原来散在 tool/mp_harness_*.dart 里、各自硬编码路径的逻辑收敛成一套
/// 可被 harness 调用的命令，统一走 1.7.10 之后的 ASCII 运行目录
/// （[easyTierRunRoot]）——旧脚本直接 `EasyTierBinaryRepo(dataDir)` 会去找
/// 中文路径下的组件，一旦用户装在中文字径就会误判「组件未安装」。
///
/// 用法：
///   dart run tool/mp_cli.dart `command` [options]
///
/// 命令：
///   check    环境自检：组件位置、core 进程、虚拟网卡 IP、日志尾部
///   peers    列当前 EasyTier 对等节点（--rpc，默认 127.0.0.1:15888）
///   lan      从 MC latest.log 嗅最近一次 LAN 发布端口
///   join     解析房间码入网，发现联机中心并给出加入地址
///   host     起联机中心 + EasyTier，保持运行并周期报告 peer
///   stop     提权结束 easytier-core
///
/// 通用选项：--data-dir `dir`  --json
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:mc_localizer_flutter/core/easytier_service.dart';
import 'package:mc_localizer_flutter/core/scaffolding.dart';

const _defaultDataDir = r'D:\MC 模组工坊\userdata';
const _defaultRoom = 'U/PTKB-W281-NWCH-8RX5';

void _log(String s) => stdout.writeln(s);

// ---------------------------------------------------------------------------
// 极简参数解析（避免为脚本额外引依赖）
// ---------------------------------------------------------------------------
class _Args {
  _Args(List<String> raw) {
    for (var i = 0; i < raw.length; i++) {
      final a = raw[i];
      if (a == '--json') {
        json = true;
      } else if (a.startsWith('--')) {
        final eq = a.indexOf('=');
        if (eq > 0) {
          values[a.substring(2, eq)] = a.substring(eq + 1);
        } else if (i + 1 < raw.length && !raw[i + 1].startsWith('--')) {
          values[a.substring(2)] = raw[++i];
        } else {
          flags.add(a.substring(2));
        }
      } else {
        positional.add(a);
      }
    }
  }

  final List<String> positional = [];
  final Map<String, String> values = {};
  final Set<String> flags = {};
  bool json = false;

  String str(String key, [String fallback = '']) =>
      values[key]?.trim().isNotEmpty == true ? values[key]!.trim() : fallback;

  int integer(String key, int fallback) =>
      int.tryParse(str(key)) ?? fallback;
}

void _emit(Map<String, dynamic> data, bool asJson, void Function() human) {
  if (asJson) {
    stdout.writeln(const JsonEncoder.withIndent('  ').convert(data));
  } else {
    human();
  }
}

// ---------------------------------------------------------------------------
// 环境探测辅助
// ---------------------------------------------------------------------------
/// 找空闲的本地 RPC 端口。旧脚本写死 15988/15989，两个实例一起跑就撞。
Future<int> _freePort() async {
  final socket = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
  final port = socket.port;
  await socket.close();
  return port;
}

Future<List<int>> _corePids() async {
  try {
    final r = await Process.run(
      'tasklist',
      ['/FI', 'IMAGENAME eq easytier-core.exe', '/FO', 'CSV', '/NH'],
      stdoutEncoding: systemEncoding,
    );
    final out = r.stdout.toString();
    if (!out.toLowerCase().contains('easytier-core')) return const [];
    final pids = <int>[];
    for (final line in out.split('\n')) {
      final cells = line.split('","');
      if (cells.length > 1) {
        final pid = int.tryParse(cells[1].replaceAll('"', '').trim());
        if (pid != null) pids.add(pid);
      }
    }
    return pids;
  } catch (_) {
    return const [];
  }
}

/// 从 ipconfig 里找 EasyTier 虚拟网卡的 IPv4。
/// 中文/英文系统字段名不同，只按「网卡名含 easytier」定位，再抓该段里的 IPv4。
Future<String> _adapterIp() async {
  try {
    final r = await Process.run('ipconfig', const [],
        stdoutEncoding: systemEncoding);
    final lines = r.stdout.toString().split('\n');
    var inAdapter = false;
    for (final line in lines) {
      if (RegExp(r'适配器|adapter', caseSensitive: false).hasMatch(line)) {
        inAdapter = line.toLowerCase().contains('easytier') ||
            line.contains('EasyTier') ||
            line.toLowerCase().contains('以太网');
        // 只认名字里明确带 EasyTier 的段，避免把普通以太网算进来
        if (inAdapter && !line.toLowerCase().contains('easytier')) {
          inAdapter = false;
        }
        continue;
      }
      if (!inAdapter) continue;
      final m = RegExp(r'IPv4[^\d]*(\d+\.\d+\.\d+\.\d+)').firstMatch(line);
      if (m != null) return m.group(1)!;
      final m2 = RegExp(r'(\d+\.\d+\.\d+\.\d+)').firstMatch(line);
      if (m2 != null && !line.contains('255.')) return m2.group(1)!;
    }
  } catch (_) {}
  return '';
}

/// 从 MC 的 latest.log 里取最近一次 LAN 发布端口（之后若已 Stopping 视为失效）。
Future<Map<String, dynamic>> _lanFromLog(String mcDir) async {
  final candidates = <File>[
    File('$mcDir${Platform.pathSeparator}logs${Platform.pathSeparator}latest.log'),
  ];
  // 也接受直接指向某个版本目录
  final versionsDir = Directory('$mcDir${Platform.pathSeparator}versions');
  if (versionsDir.existsSync()) {
    for (final v in versionsDir.listSync().whereType<Directory>()) {
      candidates.add(File(
          '${v.path}${Platform.pathSeparator}logs${Platform.pathSeparator}latest.log'));
    }
  }
  for (final f in candidates) {
    if (!f.existsSync()) continue;
    final lines = await f.readAsLines();
    int? port;
    var lanLine = -1;
    var lastStop = -1;
    for (var i = 0; i < lines.length; i++) {
      final l = lines[i];
      final m = RegExp(r'Published LAN server on port (\d+)').firstMatch(l);
      if (m != null) {
        port = int.tryParse(m.group(1) ?? '');
        lanLine = i;
      }
      if (l.contains('Stopping server') ||
          l.contains('Stopping singleplayer server')) {
        lastStop = i;
      }
    }
    final alive = port != null && lanLine > lastStop;
    return {
      'log': f.path,
      'lan_port': alive ? port : null,
      'published_at_line': lanLine,
      'stopped_at_line': lastStop,
      'alive': alive,
    };
  }
  return {'log': null, 'lan_port': null, 'alive': false};
}

// ---------------------------------------------------------------------------
// 命令实现
// ---------------------------------------------------------------------------
Future<int> _cmdCheck(_Args a) async {
  final dataDir = a.str('data-dir', _defaultDataDir);
  final runRoot = easyTierRunRoot(dataDir: dataDir);
  final repo = EasyTierBinaryRepo(dataDir, runRoot: runRoot);
  final state = repo.inspect();
  final pids = await _corePids();
  final ip = await _adapterIp();

  // core 在跑时用 CLI 拿准确的本机节点 IP（ipconfig 拿不到就靠它兜底）
  String nodeIp = ip;
  if (pids.isNotEmpty && ip.isEmpty) {
    for (final rpc in const ['127.0.0.1:15888', '127.0.0.1:15970']) {
      final r = await Process.run(
        repo.cliPath,
        ['-p', rpc, '-o', 'json', 'node'],
        stdoutEncoding: utf8,
      );
      if (r.exitCode == 0) {
        try {
          final info = EasyTierNodeInfo.fromJson(
              jsonDecode(r.stdout.toString()) as Map<String, dynamic>);
          if (info.ipv4.isNotEmpty) {
            nodeIp = info.ipv4;
            break;
          }
        } catch (_) {}
      }
    }
  }

  final data = {
    'success': state.ready,
    'data_dir': dataDir,
    'run_root': runRoot.isEmpty ? dataDir : runRoot,
    'ascii_redirect': runRoot.isNotEmpty,
    'ready': state.ready,
    'version': state.version,
    'dir': state.directory,
    'detail': state.detail,
    'core_pids': pids,
    'core_running': pids.isNotEmpty,
    'virtual_ip': nodeIp,
  };
  _emit(data, a.json, () {
    _log('数据目录   : $dataDir');
    _log('运行目录   : ${data['run_root']}${runRoot.isEmpty ? "（无需重定向）" : "（已重定向到 ASCII 路径）"}');
    _log('组件状态   : ${state.ready ? "就绪 ${state.version}" : "未就绪 ${state.detail}"}');
    _log('组件位置   : ${state.directory}');
    _log('core 进程  : ${pids.isEmpty ? "未运行" : pids.join(", ")}');
    _log('虚拟 IP    : ${nodeIp.isEmpty ? "无" : nodeIp}');
  });
  return state.ready ? 0 : 3;
}

Future<int> _cmdPeers(_Args a) async {
  final dataDir = a.str('data-dir', _defaultDataDir);
  final repo = EasyTierBinaryRepo(dataDir,
      runRoot: easyTierRunRoot(dataDir: dataDir));
  final rpc = a.str('rpc', '127.0.0.1:15888');
  final r = await Process.run(repo.cliPath, ['-p', rpc, '-o', 'json', 'peer'],
      stdoutEncoding: utf8);
  if (r.exitCode != 0) {
    final data = {
      'success': false,
      'rpc': rpc,
      'error': '连不上 RPC（core 未运行或端口不对）：${r.stderr}',
    };
    _emit(data, a.json, () => _log(data['error'] as String));
    return 4;
  }
  final peers = EasyTierPeerInfo.parse(r.stdout.toString());
  final remote = peers.where((p) => p.path != 'Local').toList();
  final centers = remote
      .where((p) => parseScaffoldingCenterPort(p.hostname) != null)
      .toList();
  final data = {
    'success': true,
    'rpc': rpc,
    'count': remote.length,
    'centers': centers.length,
    'peers': [
      for (final p in peers)
        {
          'ipv4': p.ipv4,
          'hostname': p.hostname,
          'path': p.path,
          'lat_ms': p.latMs,
          'direct': p.isDirect,
          'self': p.path == 'Local',
        }
    ],
  };
  _emit(data, a.json, () {
    _log('远端节点=${remote.length}  联机中心=${centers.length}');
    for (final p in peers) {
      final tag = p.path == 'Local' ? '自身' : (p.isDirect ? 'P2P ' : '中继');
      _log('  ${p.ipv4.padRight(15)} $tag  ${p.latMs.toStringAsFixed(1)}ms  '
          '${p.hostname.isEmpty ? "(无 hostname)" : p.hostname}');
    }
  });
  return 0;
}

Future<int> _cmdLan(_Args a) async {
  final mcDir = a.str('mc-dir', '');
  if (mcDir.isEmpty) {
    const msg = '缺少 --mc-dir（指向 .minecraft 或版本目录）';
    _emit({'success': false, 'error': msg}, a.json, () => _log(msg));
    return 2;
  }
  final res = await _lanFromLog(mcDir);
  final data = {...res, 'success': res['alive'] == true, 'mc_dir': mcDir};
  _emit(data, a.json, () {
    if (res['log'] == null) {
      _log('❌ 没找到 latest.log：$mcDir');
    } else if (res['alive'] == true) {
      _log('✅ LAN 已发布，端口 ${res['lan_port']}');
      _log('   日志：${res['log']}');
    } else {
      _log('❌ LAN 未发布（或世界已关闭）');
      _log('   日志：${res['log']}');
      _log('   操作：进世界 → Esc → World Options → Multiplayer → Lan: ON');
    }
  });
  return res['alive'] == true ? 0 : 1;
}

Future<int> _cmdJoin(_Args a) async {
  final dataDir = a.str('data-dir', _defaultDataDir);
  final code = a.str('room', _defaultRoom);
  final wait = a.integer('wait', 60);
  final room = ScaffoldingRoom.decode(code);
  if (room == null) {
    const msg = '房间码无效（需 U/ 开头且校验位正确）';
    _emit({'success': false, 'error': msg, 'room': code}, a.json,
        () => _log('❌ $msg：$code'));
    return 2;
  }

  final repo = EasyTierBinaryRepo(dataDir,
      runRoot: easyTierRunRoot(dataDir: dataDir));
  final state = repo.inspect();
  if (!state.ready) {
    _emit({'success': false, 'error': 'EasyTier 未就绪：${state.detail}'},
        a.json, () => _log('❌ EasyTier 未就绪：${state.detail}'));
    return 3;
  }

  final controller = EasyTierController(repo);
  final rpcPort = await _freePort();
  final rpc = '127.0.0.1:$rpcPort';
  final etRoom = RoomCode(
    networkName: room.networkName,
    networkSecret: room.networkSecret,
    gamePort: 0,
    nodes: kEasyTierDefaultNodes,
  );

  String centerIp = '';
  int? centerPort;
  int? gamePort;
  var peerCount = 0;
  String selfIp = '';
  String nodeRaw = '';
  try {
    if (!a.json) _log('入网中（RPC $rpc）…');
    await controller.start(room: etRoom, rpcPortal: rpc);

    // 直接取 easytier-cli 原始输出：不同版本字段名不一样（ipv4_addr / ipv4），
    // 拿不到 IP 时要能看到原文，而不是只看到一句「无」。
    //
    // 注意时序：RPC 端口就绪 ≠ 虚拟 IP 已分配。TUN 网卡建好后还要等 DHCP
    // 从对端拿到地址，实测 5~20 秒；只查一次会误判成「联机不可用」。
    final ipDeadline = DateTime.now().add(const Duration(seconds: 25));
    while (DateTime.now().isBefore(ipDeadline)) {
      final nr = await Process.run(
        repo.cliPath,
        ['-p', rpc, '-o', 'json', 'node'],
        stdoutEncoding: utf8,
      );
      if (nr.exitCode == 0) {
        nodeRaw = nr.stdout.toString();
        final node = await controller.nodeInfo();
        selfIp = node?.ipv4 ?? '';
        if (selfIp.isEmpty) {
          // 兜底：从原文里抓任何形如 x.x.x.x/yy 的虚拟地址
          final m = RegExp(r'"(\d+\.\d+\.\d+\.\d+/\d+)"').firstMatch(nodeRaw);
          // CLI 的 ipv4 是 10.x.x.x/24，必须剥后缀：self_ip 会进显示层，
          // 带 /24 会让后续拼接的 host:port 无法连接。
          if (m != null) selfIp = normalizeEasyTierIpv4(m.group(1)!);
        }
        if (selfIp.isNotEmpty) break;
      }
      await Future<void>.delayed(const Duration(seconds: 2));
    }

    final deadline = DateTime.now().add(Duration(seconds: wait));
    while (DateTime.now().isBefore(deadline)) {
      final peers = await controller.peers();
      // 自己也会出现在 peer 列表里（cost=Local），只数远端节点，
      // 否则「只有自己 + 一个公共中继」会被报成 peer 数 2，看着像有人在线。
      peerCount = peers.where((p) => p.path != 'Local').length;
      for (final p in peers) {
        final port = parseScaffoldingCenterPort(p.hostname);
        if (port != null && p.ipv4.isNotEmpty) {
          centerIp = p.ipv4;
          centerPort = port;
          break;
        }
      }
      if (centerIp.isNotEmpty) break;
      await Future<void>.delayed(const Duration(seconds: 2));
    }

    if (centerIp.isNotEmpty) {
      gamePort = centerPort;
      final client = ScaffoldingClient(centerIp, centerPort!);
      try {
        final actual = await client.serverPort();
        if (actual > 0) gamePort = actual;
      } catch (e) {
        if (!a.json) _log('联机中心查询失败（沿用 hostname 端口）：$e');
      }
    }

    final data = {
      'success': centerIp.isNotEmpty,
      'room': code,
      'self_ip': selfIp,
      'peers': peerCount,
      'center_ip': centerIp,
      'center_port': centerPort,
      'game_port': gamePort,
      'join_address': centerIp.isEmpty ? null : '$centerIp:${gamePort ?? centerPort}',
      'node_raw': nodeRaw.length > 800 ? nodeRaw.substring(0, 800) : nodeRaw,
    };
    _emit(data, a.json, () {
      _log('本机虚拟 IP : ${selfIp.isEmpty ? "无" : selfIp}');
      _log('peer 数     : $peerCount');
      if (centerIp.isEmpty) {
        _log('❌ ${wait}s 内没发现联机中心（scaffolding-mc-server-*）');
      } else {
        _log('✅ 联机中心  : $centerIp:$centerPort');
        _log('加入地址    : $centerIp:$gamePort');
      }
    });
    return centerIp.isEmpty ? 5 : 0;
  } catch (e) {
    _emit({'success': false, 'room': code, 'error': '$e'}, a.json,
        () => _log('❌ $e'));
    return 4;
  } finally {
    await controller.stop();
  }
}

Future<int> _cmdHost(_Args a) async {
  final dataDir = a.str('data-dir', _defaultDataDir);
  final code = a.str('room', _defaultRoom);
  final gamePort = a.integer('port', 0);
  final seconds = a.integer('seconds', 600);
  final room = ScaffoldingRoom.decode(code);
  if (room == null) {
    const msg = '房间码无效（需 U/ 开头且校验位正确）';
    _emit({'success': false, 'error': msg}, a.json, () => _log('❌ $msg'));
    return 2;
  }

  final repo = EasyTierBinaryRepo(dataDir,
      runRoot: easyTierRunRoot(dataDir: dataDir));
  final state = repo.inspect();
  if (!state.ready) {
    _emit({'success': false, 'error': 'EasyTier 未就绪：${state.detail}'},
        a.json, () => _log('❌ EasyTier 未就绪：${state.detail}'));
    return 3;
  }

  // hostname 里写的是「联机中心端口」，不是游戏端口（与 easytier_panel 一致）
  final center = ScaffoldingServer(hostName: 'fengchuan', vendor: 'PCL.Proto');
  final centerPort = await center.start();
  if (gamePort > 0) center.setGamePort(gamePort);

  final controller = EasyTierController(repo);
  final rpcPort = await _freePort();
  final rpc = '127.0.0.1:$rpcPort';
  final hostname = 'scaffolding-mc-server-$centerPort';

  try {
    await controller.start(
      room: RoomCode(
        networkName: room.networkName,
        networkSecret: room.networkSecret,
        gamePort: gamePort,
        nodes: kEasyTierDefaultNodes,
      ),
      rpcPortal: rpc,
      hostname: hostname,
    );
  } catch (e) {
    await center.stop();
    _emit({'success': false, 'error': '$e'}, a.json, () => _log('❌ $e'));
    return 4;
  }

  // 等 DHCP 分配虚拟 IP（RPC 就绪 ≠ 有 IP，实测差 5~20 秒）
  String selfIp = '';
  final ipDeadline = DateTime.now().add(const Duration(seconds: 25));
  while (DateTime.now().isBefore(ipDeadline)) {
    final n = await controller.nodeInfo();
    if ((n?.ipv4 ?? '').isNotEmpty) {
      selfIp = n!.ipv4;
      break;
    }
    await Future<void>.delayed(const Duration(seconds: 2));
  }

  // 本地协议自检：用联机中心客户端连本机的中心，确认 hostname 广播的端口
  // 能被正确解析成游戏端口。这一步不走 EasyTier，验证的是陶瓦兼容协议本身。
  int? probedPort;
  try {
    final client = ScaffoldingClient('127.0.0.1', centerPort);
    final p = await client.serverPort();
    if (p > 0) probedPort = p;
  } catch (_) {}

  final data = {
    'success': true,
    'room': code,
    'rpc': rpc,
    'center_port': centerPort,
    'game_port': gamePort,
    'hostname': hostname,
    'self_ip': selfIp,
    'center_probe_port': probedPort,
    'seconds': seconds,
  };
  _emit(data, a.json, () {
    _log('✅ 联机中心监听 0.0.0.0:$centerPort → 游戏端口 ${gamePort == 0 ? "未设置" : gamePort}');
    _log('   EasyTier RPC  : $rpc');
    _log('   本机虚拟 IP   : ${selfIp.isEmpty ? "25s 内未分配（可能无对端 DHCP）" : selfIp}');
    _log('   协议自检      : ${probedPort == null ? "❌ 读不到游戏端口" : "✅ 客户端读到 $probedPort"}');
    _log('   房间码        : $code');
    _log('   保持 ${seconds}s，Ctrl+C 结束');
  });

  final timer = Timer.periodic(const Duration(seconds: 15), (_) async {
    final peers = await controller.peers();
    final remote = peers.where((p) => p.path != 'Local').toList();
    final centers = remote
        .where((p) => parseScaffoldingCenterPort(p.hostname) != null)
        .length;
    if (!a.json) _log('[peer] 远端=${remote.length} 联机中心=$centers');
  });
  await Future<void>.delayed(Duration(seconds: seconds));
  timer.cancel();
  await center.stop();
  await controller.stop();
  return 0;
}

Future<int> _cmdStop(_Args a) async {
  final dataDir = a.str('data-dir', _defaultDataDir);
  final repo = EasyTierBinaryRepo(dataDir,
      runRoot: easyTierRunRoot(dataDir: dataDir));
  final controller = EasyTierController(repo);
  // stop() 内部走提权 taskkill；_rpcPortal 为空时直接返回，这里直接调底层
  try {
    final before = await _corePids();
    if (before.isEmpty) {
      _emit({'success': true, 'killed': 0, 'note': 'core 本来就没在跑'}, a.json,
          () => _log('core 未运行，无需处理'));
      return 0;
    }
    await controller.stop();
    // controller.stop() 在 _rpcPortal 为空时不动手，补一次提权 taskkill
    if ((await _corePids()).isNotEmpty) {
      await Process.run('powershell', [
        '-NoProfile',
        '-NonInteractive',
        '-Command',
        'Start-Process -FilePath taskkill.exe '
            "-ArgumentList @('/IM','easytier-core.exe','/F') "
            '-Verb RunAs -Wait -WindowStyle Hidden',
      ]);
    }
    await Future<void>.delayed(const Duration(seconds: 2));
    final after = await _corePids();
    _emit({'success': after.isEmpty, 'killed': before.length, 'remaining': after},
        a.json, () {
      _log(after.isEmpty ? '✅ core 已结束（${before.length} 个）' : '❌ 仍有残留：$after');
    });
    return after.isEmpty ? 0 : 1;
  } catch (e) {
    _emit({'success': false, 'error': '$e'}, a.json, () => _log('❌ $e'));
    return 1;
  }
}

// ---------------------------------------------------------------------------
Future<void> main(List<String> argv) async {
  if (argv.isEmpty) {
    _log('用法：dart run tool/mp_cli.dart <check|peers|lan|join|host|stop> [选项] [--json]');
    exit(2);
  }
  final command = argv.first;
  final a = _Args(argv.skip(1).toList());
  final code = switch (command) {
    'check' => await _cmdCheck(a),
    'peers' => await _cmdPeers(a),
    'lan' => await _cmdLan(a),
    'join' => await _cmdJoin(a),
    'host' => await _cmdHost(a),
    'stop' => await _cmdStop(a),
    _ => () {
        _log('未知命令：$command');
        return 2;
      }(),
  };
  exit(code);
}
