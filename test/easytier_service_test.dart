import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/easytier_service.dart';
import 'package:mc_localizer_flutter/core/update_checker.dart' show sha256File;

void main() {
  group('EasyTier 组件文件清单', () {
    test('Packet.dll 是 core 硬依赖，必须在必需清单且不在废弃清单', () {
      expect(kEasyTierRequiredFiles, contains('Packet.dll'));
      expect(kEasyTierObsoleteFiles, isNot(contains('Packet.dll')));
      // 官方 zip 自带 Packet.dll（sha256 由 components manifest 校验），
      // 只把 WinDivert 当废弃文件——它才是可选且会触发杀软误报的驱动。
      expect(kEasyTierObsoleteFiles, contains('WinDivert64.sys'));
    });

    test('随包分发的组件目录齐全且与 manifest 哈希一致', () async {
      // 防止打包时漏文件：Packet.dll 曾因被误判多余而从组件包删除，
      // 导致没装 Npcap 的用户机器启动 core 报错。这条测试守住随包产物。
      final dir = Directory('components${Platform.pathSeparator}easytier'
          '${Platform.pathSeparator}$kEasyTierVersion');
      expect(dir.existsSync(), isTrue, reason: '内置组件目录缺失：${dir.path}');
      final manifest = File('${dir.path}${Platform.pathSeparator}manifest.json');
      expect(manifest.existsSync(), isTrue, reason: 'manifest.json 缺失');
      final m = jsonDecode(manifest.readAsStringSync()) as Map;
      final files = m['files'] as Map;
      for (final name in kEasyTierRequiredFiles) {
        final f = File('${dir.path}${Platform.pathSeparator}$name');
        expect(f.existsSync(), isTrue, reason: '随包组件缺文件：$name');
        final expected = files[name] as String?;
        expect(expected, isNotNull, reason: 'manifest 未登记 $name 的哈希');
        expect(await sha256File(f.path), expected);
      }
    });
  });

  group('房间码编解码', () {
    test('往返一致：包含端口、指纹、默认节点', () {
      final code = RoomCode.create(
        gamePort: 25565,
        modFingerprint: 'abc123def456',
      );
      final encoded = code.encode();
      expect(encoded.startsWith('ET1.'), isTrue);
      expect(encoded.contains('='), isFalse); // base64url 去掉了 padding

      final back = RoomCode.decode(encoded);
      expect(back, isNotNull);
      expect(back!.networkName, code.networkName);
      expect(back.networkSecret, code.networkSecret);
      expect(back.gamePort, 25565);
      expect(back.modFingerprint, 'abc123def456');
      expect(back.nodes, kEasyTierDefaultNodes);
    });

    test('房主中继端点随房间码传递，解码时去掉尾斜杠', () {
      final code = RoomCode.create(
        gamePort: 25565,
        relayEndpoint: 'tcp://1.2.3.4:11010/',
      );
      final back = RoomCode.decode(code.encode())!;
      expect(back.relayEndpoint, 'tcp://1.2.3.4:11010');
    });

    test('默认节点也随房间码传递，旧版好友按房主节点列表入网', () {
      final code = RoomCode.create(gamePort: 25565);
      final encoded = code.encode();
      var payload = encoded.substring(4);
      while (payload.length % 4 != 0) {
        payload += '=';
      }
      final json = jsonDecode(utf8.decode(base64Url.decode(payload))) as Map;
      expect(json['e'], kEasyTierDefaultNodes);
    });

    test('自定义节点随房间码传递', () {
      final nodes = ['tcp://my-relay.example:11010'];
      final code = RoomCode.create(
        gamePort: 12345,
        nodes: nodes,
      );
      final back = RoomCode.decode(code.encode());
      expect(back!.nodes, nodes);
    });

    test('无效输入返回 null，不抛异常', () {
      for (final bad in [
        '',
        'hello',
        'ET1.',
        'ET1.@@@',
        'ET1.${base64Url.encode(utf8.encode('{"n":"x","s":"y","p":0}'))}',
        'ET1.${base64Url.encode(utf8.encode('not json'))}',
      ]) {
        expect(RoomCode.decode(bad), isNull, reason: '输入: $bad');
      }
    });

    test('空指纹可省略，解码后为空串', () {
      final code = RoomCode.create(gamePort: 25565);
      final back = RoomCode.decode(code.encode())!;
      expect(back.modFingerprint, '');
    });

    test('两次生成的房间名与密钥不同（随机性）', () {
      final a = RoomCode.create(gamePort: 25565);
      final b = RoomCode.create(gamePort: 25565);
      expect(a.networkName == b.networkName, isFalse);
      expect(a.networkSecret == b.networkSecret, isFalse);
    });
  });

  group('CLI 启动参数', () {
    test('包含网络身份、公共节点、RPC 端口，且用 PowerShell 提权', () {
      final room = RoomCode.create(gamePort: 25565);
      final cmd = EasyTierController.buildEasyTierLaunchCommand(
        corePath: r'C:\Program Files\et\easytier-core.exe',
        room: room,
        rpcPortal: '127.0.0.1:15999',
      );
      expect(cmd, contains('Start-Process'));
      expect(cmd, contains('-Verb RunAs'));
      // 提权 core 是控制台程序；必须显式隐藏，否则会弹出独立黑框。
      expect(cmd, contains('-WindowStyle Hidden'));
      expect(cmd, contains('easytier-core.exe'));
      expect(cmd, contains(room.networkName));
      expect(cmd, contains(room.networkSecret));
      expect(cmd, contains('public.easytier.cn'));
      // 2026-12：官方域名偶发 NXDomain，默认节点必须带陶瓦在用节点兜底。
      expect(cmd, contains('183.66.27.22:39409'));
      expect(cmd, contains('127.0.0.1:15999'));
      // 回归：PowerShell -Command 下 -ArgumentList 必须用 @(...) 数组语法，
      // 空格分隔的多个引号串会被当成 Start-Process 的额外位置参数而启动失败。
      expect(cmd, contains('-ArgumentList @('));
      expect(cmd, contains("'-d', '--network-name'"));
    });

    test('组件日志写入软件可读文件并使用 info 级滚动日志', () {
      final cmd = EasyTierController.buildEasyTierLaunchCommand(
        corePath: r'C:\et\easytier-core.exe',
        room: RoomCode.create(gamePort: 25565),
        rpcPortal: '127.0.0.1:15888',
        logDir: r'C:\et\logs',
      );
      expect(cmd, contains("'--file-log-dir', 'C:\\et\\logs'"));
      expect(cmd, contains("'--file-log-level', 'info'"));
      expect(cmd, contains("'--file-log-size', '5'"));
      expect(cmd, contains("'--file-log-count', '1'"));
      expect(cmd, contains('-WindowStyle Hidden'));
    });

    test('默认 hostname 为 mc-workshop，通用房可传联机中心 hostname', () {
      final cmd = EasyTierController.buildEasyTierLaunchCommand(
        corePath: r'C:\et\core.exe',
        room: RoomCode.create(gamePort: 25565),
        rpcPortal: '127.0.0.1:15888',
      );
      expect(cmd, contains('mc-workshop'));

      final shared = EasyTierController.buildEasyTierLaunchCommand(
        corePath: r'C:\et\core.exe',
        room: RoomCode.create(gamePort: 25565),
        rpcPortal: '127.0.0.1:15888',
        hostname: 'scaffolding-mc-server-33768',
      );
      expect(shared, contains('scaffolding-mc-server-33768'));
      expect(shared, isNot(contains('mc-workshop')));
    });

    test('hostname 必须用 --hostname 而不是 -m（实例名）', () {
      // 回归：EasyTier 2.6.4 里 `-m` 是 --instance-name，只有 --hostname
      // 才写进 peer.hostname。用错参数时房主的 scaffolding-mc-server-xxxx
      // 会变成机器名，房客发现不了联机中心，一直弹「还没发现房主节点」。
      final cmd = EasyTierController.buildEasyTierLaunchCommand(
        corePath: r'C:\et\core.exe',
        room: RoomCode.create(gamePort: 25565),
        rpcPortal: '127.0.0.1:15888',
        hostname: 'scaffolding-mc-server-50071',
      );
      expect(cmd, contains("'--hostname', 'scaffolding-mc-server-50071'"));
      expect(cmd, isNot(contains("'-m'")));
      expect(cmd, isNot(contains('--instance-name')));
    });

    test('自选节点覆盖房间码默认节点', () {
      final room = RoomCode.create(gamePort: 25565);
      final cmd = EasyTierController.buildEasyTierLaunchCommand(
        corePath: r'C:\et\core.exe',
        room: room,
        rpcPortal: '127.0.0.1:15888',
        extraNodes: ['udp://my.node:11010'],
      );
      expect(cmd, contains('my.node:11010'));
      expect(cmd, isNot(contains('public.easytier.cn')));
    });

    test('中继贡献开启时追加监听参数与对外端点', () {
      final cmd = EasyTierController.buildEasyTierLaunchCommand(
        corePath: r'C:\et\core.exe',
        room: RoomCode.create(gamePort: 25565),
        rpcPortal: '127.0.0.1:15888',
        relay: const EasyTierRelayConfig(
          enabled: true,
          listenPort: 11010,
          publicEndpoint: 'tcp://1.2.3.4:11010/',
        ),
      );
      expect(cmd, contains('-l'));
      expect(cmd, contains('tcp://:11010'));
      expect(cmd, contains('udp://:11010'));
      expect(cmd, contains('--mapped-listeners'));
      expect(cmd, contains('tcp://1.2.3.4:11010'));
      expect(cmd, isNot(contains('11010/')));
    });

    test('中继未开启或端口非法时不追加任何参数', () {
      final room = RoomCode.create(gamePort: 25565);
      final off = EasyTierController.buildEasyTierLaunchCommand(
        corePath: r'C:\et\core.exe',
        room: room,
        rpcPortal: '127.0.0.1:15888',
        relay: const EasyTierRelayConfig(enabled: false),
      );
      expect(off, isNot(contains('--mapped-listeners')));
      expect(off, isNot(contains('tcp://:')));

      final bad = const EasyTierRelayConfig(enabled: true, listenPort: 0);
      expect(bad.isValid, isFalse);
      expect(bad.args, isEmpty);
    });

    test('UDP 广播中继开关：默认不加参数，开启时追加 flag 与 true', () {
      final room = RoomCode.create(gamePort: 25565);
      final off = EasyTierController.buildEasyTierLaunchCommand(
        corePath: r'C:\et\core.exe',
        room: room,
        rpcPortal: '127.0.0.1:15888',
      );
      expect(off, isNot(contains('--enable-udp-broadcast-relay')));
      // 回归：开关关闭时不能遗留裸的 'true' 位置参数（否则 core 以 unexpected argument 退出）。
      expect(off, isNot(contains(", 'true'")));

      final on = EasyTierController.buildEasyTierLaunchCommand(
        corePath: r'C:\et\core.exe',
        room: room,
        rpcPortal: '127.0.0.1:15888',
        enableBroadcastRelay: true,
      );
      expect(on, contains('--enable-udp-broadcast-relay'));
      expect(on, contains("'--enable-udp-broadcast-relay', 'true'"));
    });

    test('单引号路径转义正确（PowerShell 注入防护）', () {
      final cmd = EasyTierController.buildEasyTierLaunchCommand(
        corePath: "C:/it's/et/core.exe",
        room: RoomCode.create(gamePort: 25565),
        rpcPortal: '127.0.0.1:15888',
      );
      expect(cmd, contains("it''s"));
    });
  });

  group('CLI 状态解析', () {
    test('node JSON 解析 IP / 版本 / NAT 类型', () {
      const raw = '''
{
  "peer_id": 707315708,
  "ipv4_addr": "10.126.126.1",
  "hostname": "MY-PC",
  "version": "2.6.4-8428a89d",
  "stun_info": {"udp_nat_type": 6, "tcp_nat_type": 6}
}
''';
      final info = EasyTierNodeInfo.fromJson(
        jsonDecode(raw) as Map<String, dynamic>,
      );
      expect(info.ipv4, '10.126.126.1');
      expect(info.hostname, 'MY-PC');
      expect(info.version, '2.6.4-8428a89d');
      expect(info.natType, 6);
    });

    test('node JSON 的 CIDR 地址剥成裸 IP（2.6.4 CLI）', () {
      final info = EasyTierNodeInfo.fromJson({
        'ipv4_addr': '10.126.126.1/24',
        'hostname': 'MY-PC',
      });
      expect(info.ipv4, '10.126.126.1');
    });

    test('peer JSON 的 CIDR 地址剥成裸 IP（含 ipv4_addr 旧字段）', () {
      final peers = EasyTierPeerInfo.parse('''
[
  {"ipv4":"10.126.126.2/24","hostname":"friend","cost":"p2p"},
  {"ipv4_addr":"10.126.126.3/24","hostname":"old","cost":"relay"}
]
''');
      expect(peers.map((p) => p.ipv4), ['10.126.126.2', '10.126.126.3']);
    });

    test('peer JSON 数组解析直连/中继、延迟、丢包', () {
      const raw = '''
[
  {"ipv4_addr":"10.126.126.1","hostname":"host","cost":"Local","lat_ms":0,"loss_rate":0,"tunnel_proto":"udp"},
  {"ipv4_addr":"10.126.126.2","hostname":"friend","cost":"p2p","lat_ms":3.45,"loss_rate":0,"tunnel_proto":"udp"},
  {"ipv4_addr":"10.126.126.3","hostname":"relayed","cost":"relay","lat_ms":27.8,"loss_rate":0.5,"tunnel_proto":"tcp"}
]
''';
      final peers = EasyTierPeerInfo.parse(raw);
      expect(peers.length, 3);
      expect(peers[0].isDirect, isTrue);
      expect(peers[1].isDirect, isTrue);
      expect(peers[1].latMs, 3.45);
      expect(peers[2].isDirect, isFalse);
      expect(peers[2].lossRate, 0.5);
    });

    test('peer JSON 真实字段 ipv4 也能解析（2.6.4 CLI）', () {
      const raw = '''
[
  {"ipv4":"10.144.144.1","hostname":"scaffolding-mc-server-13448","cost":"p2p","lat_ms":"0.39","loss_rate":"0.0%","tunnel_proto":"tcp"}
]
''';
      final peers = EasyTierPeerInfo.parse(raw);
      expect(peers.length, 1);
      expect(peers.first.ipv4, '10.144.144.1');
      expect(peers.first.hostname, 'scaffolding-mc-server-13448');
    });

    test('peer JSON 包裹在 data 字段里也能解析', () {
      const raw = '{"data":[{"hostname":"x","cost":"p2p","lat_ms":1.2}]}';
      final peers = EasyTierPeerInfo.parse(raw);
      expect(peers.length, 1);
      expect(peers.first.hostname, 'x');
      expect(peers.first.latMs, 1.2);
    });

    test('非法 JSON 返回空列表', () {
      expect(EasyTierPeerInfo.parse('not json'), isEmpty);
    });
  });

  group('二进制仓库', () {
    test('inspect 在缺文件时给出明确清单', () {
      final tmp = Directory.systemTemp.createTempSync('et_repo_test');
      addTearDown(() => tmp.deleteSync(recursive: true));
      final repo = EasyTierBinaryRepo(tmp.path);
      final state = repo.inspect();
      expect(state.ready, isFalse);
      expect(state.detail, contains('easytier-core.exe'));
      expect(state.detail, contains('easytier-cli.exe'));
    });

    test('文件齐全时 ready', () {
      final tmp = Directory.systemTemp.createTempSync('et_repo_ready');
      addTearDown(() => tmp.deleteSync(recursive: true));
      final repo = EasyTierBinaryRepo(tmp.path);
      Directory(repo.versionDir).createSync(recursive: true);
      for (final name in kEasyTierRequiredFiles) {
        File('${repo.versionDir}${Platform.pathSeparator}$name')
            .writeAsBytesSync([1, 2, 3]);
      }
      expect(repo.inspect().ready, isTrue);
    });

    test('内置组件直接安装到数据目录，无需下载', () async {
      final tmp = Directory.systemTemp.createTempSync('et_bundled');
      addTearDown(() => tmp.deleteSync(recursive: true));
      final bundledRoot = '${tmp.path}${Platform.pathSeparator}bundled';
      final bundledVersion = '$bundledRoot${Platform.pathSeparator}easytier'
          '${Platform.pathSeparator}$kEasyTierVersion';
      Directory(bundledVersion).createSync(recursive: true);
      final hashes = <String, String>{};
      for (final name in kEasyTierRequiredFiles) {
        final f = File('$bundledVersion${Platform.pathSeparator}$name');
        f.writeAsStringSync('bundled-$name');
        hashes[name] = await sha256File(f.path);
      }
      File('$bundledVersion${Platform.pathSeparator}manifest.json')
          .writeAsStringSync(jsonEncode({
        'version': kEasyTierVersion,
        'files': hashes,
      }));

      final repo = EasyTierBinaryRepo(
        '${tmp.path}${Platform.pathSeparator}data',
        bundledRoot: bundledRoot,
      );
      expect(repo.hasBundled, isTrue);
      expect(repo.inspect().ready, isFalse);
      final state = await repo.ensureInstalled();
      expect(state.ready, isTrue);
      expect(state.bundled, isTrue);
      expect(File(repo.corePath).readAsStringSync(),
          'bundled-easytier-core.exe');
      expect((await repo.ensureInstalled()).ready, isTrue);
    });

    test('内置组件哈希与清单不符时拒绝安装', () async {
      final tmp = Directory.systemTemp.createTempSync('et_bundled_bad');
      addTearDown(() => tmp.deleteSync(recursive: true));
      final bundledRoot = '${tmp.path}${Platform.pathSeparator}bundled';
      final bundledVersion = '$bundledRoot${Platform.pathSeparator}easytier'
          '${Platform.pathSeparator}$kEasyTierVersion';
      Directory(bundledVersion).createSync(recursive: true);
      for (final name in kEasyTierRequiredFiles) {
        File('$bundledVersion${Platform.pathSeparator}$name')
            .writeAsStringSync('bad-$name');
      }
      File('$bundledVersion${Platform.pathSeparator}manifest.json')
          .writeAsStringSync(jsonEncode({
        'version': kEasyTierVersion,
        'files': {kEasyTierRequiredFiles.first: '0' * 64},
      }));
      final repo = EasyTierBinaryRepo(
        '${tmp.path}${Platform.pathSeparator}data',
        bundledRoot: bundledRoot,
      );
      await expectLater(
        repo.ensureInstalled(),
        throwsA(isA<EasyTierInstallException>().having(
          (e) => e.toString(),
          'message',
          contains('校验失败'),
        )),
      );
      expect(File(repo.corePath).existsSync(), isFalse);
    });
  });

  group('软件内组件日志', () {
    test('滚动日志按时间正序返回，logTail 保持倒序错误摘要', () {
      final tmp = Directory.systemTemp.createTempSync('et_embedded_log');
      addTearDown(() => tmp.deleteSync(recursive: true));
      final logDir = Directory(
        '${tmp.path}${Platform.pathSeparator}easytier'
        '${Platform.pathSeparator}logs',
      )..createSync(recursive: true);
      File('${logDir.path}${Platform.pathSeparator}easytier.log')
          .writeAsStringSync('one\ntwo\nthree\nfour\n');
      final controller = EasyTierController(EasyTierBinaryRepo(tmp.path));
      expect(controller.recentLogLines(maxLines: 3), ['two', 'three', 'four']);
      expect(controller.logTail(maxLines: 2), 'four | three');
    });
  });
}
