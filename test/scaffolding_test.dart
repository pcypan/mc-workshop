/// Scaffolding 通用联机协议：房间码解析、中心发现、TCP 报文往返。
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/easytier_service.dart'
    show EasyTierPeerInfo;
import 'package:mc_localizer_flutter/core/scaffolding.dart';

void main() {
  group('通用房间码解析', () {
    test('规范示例码 U/YNZE-U61D-2206-HXRG 正确换算网络参数', () {
      final room = ScaffoldingRoom.decode('U/YNZE-U61D-2206-HXRG');
      expect(room, isNotNull);
      expect(room!.networkPart, 'YNZE-U61D');
      expect(room.secretPart, '2206-HXRG');
      expect(room.networkName, 'scaffolding-mc-YNZE-U61D');
      expect(room.networkSecret, '2206-HXRG');
      expect(room.code, 'U/YNZE-U61D-2206-HXRG');
    });

    test('小写与空白容错', () {
      final room = ScaffoldingRoom.decode('  u/ynze-u61d-2206-hxrg  ');
      expect(room, isNotNull);
      expect(room!.code, 'U/YNZE-U61D-2206-HXRG');
    });

    test('校验位错误被拒（改动末位一个字符）', () {
      // 原示例末位 G，改成 H 会破坏 mod 7 校验。
      expect(ScaffoldingRoom.decode('U/YNZE-U61D-2206-HXRH'), isNull);
    });

    test('非法字符 I / O 被拒', () {
      expect(ScaffoldingRoom.decode('U/INZE-U61D-2206-HXRG'), isNull);
      expect(ScaffoldingRoom.decode('U/YNZE-U61D-2206-HXRO'), isNull);
    });

    test('长度不对 / 非 U 开头被拒', () {
      expect(ScaffoldingRoom.decode('ET1.abc'), isNull);
      expect(ScaffoldingRoom.decode('U/YNZE-U61D-2206-HXR'), isNull);
      expect(ScaffoldingRoom.decode('U/YNZE-U61D-2206-HXRGH'), isNull);
      expect(ScaffoldingRoom.decode(''), isNull);
    });

    test('looksLike 只做前缀判断，不校验', () {
      expect(ScaffoldingRoom.looksLike(' u/abc '), isTrue);
      expect(ScaffoldingRoom.looksLike('ET1.abc'), isFalse);
    });
  });

  group('联机中心发现', () {
    test('合法 hostname 解析端口', () {
      expect(parseScaffoldingCenterPort('scaffolding-mc-server-33768'), 33768);
      expect(parseScaffoldingCenterPort('SCAFFOLDING-MC-SERVER-1025'), 1025);
      expect(parseScaffoldingCenterPort('scaffolding-mc-server-65535'), 65535);
    });

    test('越界 / 非数字 / 非中心 hostname 被拒', () {
      expect(parseScaffoldingCenterPort('scaffolding-mc-server-77844'), isNull);
      expect(parseScaffoldingCenterPort('scaffolding-mc-server-1024'), isNull);
      expect(parseScaffoldingCenterPort('scaffolding-mc-server-n8'), isNull);
      expect(parseScaffoldingCenterPort('mc-workshop'), isNull);
      expect(parseScaffoldingCenterPort(''), isNull);
    });

    test('从 peers 中找出第一个合法中心', () {
      final center = ScaffoldingCenter.fromPeers([
        const EasyTierPeerInfo(ipv4: '10.126.1.2', hostname: 'mc-workshop'),
        const EasyTierPeerInfo(
          ipv4: '10.126.1.9',
          hostname: 'scaffolding-mc-server-33768',
        ),
        const EasyTierPeerInfo(
          ipv4: '10.126.1.8',
          hostname: 'scaffolding-mc-server-25565',
        ),
      ]);
      expect(center, isNotNull);
      expect(center!.ipv4, '10.126.1.9');
      expect(center.port, 33768);
    });

    test('无合法中心返回 null', () {
      expect(
        ScaffoldingCenter.fromPeers([
          const EasyTierPeerInfo(ipv4: '10.126.1.2', hostname: 'mc-workshop'),
        ]),
        isNull,
      );
    });
  });

  group('通用房间码生成', () {
    test('生成的码可被自身解析，且 100 次都合法', () {
      for (var i = 0; i < 100; i++) {
        final room = ScaffoldingRoom.generate();
        final back = ScaffoldingRoom.decode(room.code);
        expect(back, isNotNull, reason: '生成码 ${room.code} 应合法');
        expect(back!.code, room.code);
        expect(room.networkName, 'scaffolding-mc-${room.networkPart}');
      }
    });
  });

  group('联机中心 TCP 服务端', () {
    test('基础协议往返：ping / protocols / server_port / player 心跳 / 列表',
        () async {
      final server = ScaffoldingServer(hostName: '房主');
      final port = await server.start();
      addTearDown(server.stop);
      server.setGamePort(25565);

      final client = ScaffoldingClient('127.0.0.1', port);

      expect(await client.ping(), isTrue);
      expect(await client.serverPort(), 25565);

      final protocols = await client.protocols();
      expect(protocols, contains('c:ping'));
      expect(protocols, contains('c:player_profiles_list'));

      await client.playerPing(
        name: '小明',
        machineId: 'machine-xiaoming',
        vendor: 'terracotta',
      );
      // 等服务端记录心跳。
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(server.players.any((p) => p.name == '小明'), isTrue);
      expect(
        server.players.firstWhere((p) => p.name == '小明').isHost,
        isFalse,
      );
      expect(
        server.players.firstWhere((p) => p.isHost).name,
        '房主',
      );

      final profiles = await client.profiles();
      expect(profiles.length, 2);
      expect(profiles.any((p) => p.name == '房主' && p.isHost), isTrue);
      expect(profiles.any((p) => p.name == '小明' && !p.isHost), isTrue);
    });

    test('游戏端口未设置时返回状态 32', () async {
      final server = ScaffoldingServer(hostName: '房主');
      final port = await server.start();
      addTearDown(server.stop);

      final client = ScaffoldingClient('127.0.0.1', port);
      await expectLater(
        client.serverPort(),
        throwsA(isA<ScaffoldingException>().having(
          (e) => e.status,
          'status',
          32,
        )),
      );
      server.setGamePort(30000);
      expect(await client.serverPort(), 30000);
    });
  });

  group('TCP 协议客户端', () {
    ServerSocket? server;
    final connections = <Socket>[];
    int mockServerPortStatus = 0;

    setUp(() async {
      connections.clear();
      mockServerPortStatus = 0;
      // 一次请求一个短连接；服务端按请求体回包。
      server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      server!.listen((socket) {
        connections.add(socket);
        final buffer = <int>[];
        socket.listen((chunk) {
          buffer.addAll(chunk);
          if (buffer.length < 5) return;
          final typeLen = buffer[0];
          if (buffer.length < 1 + typeLen + 4) return;
          final type = utf8.decode(buffer.sublist(1, 1 + typeLen));
          final bodyLenOffset = 1 + typeLen;
          final bodyLen = (buffer[bodyLenOffset] << 24) |
              (buffer[bodyLenOffset + 1] << 16) |
              (buffer[bodyLenOffset + 2] << 8) |
              buffer[bodyLenOffset + 3];
          final bodyStart = bodyLenOffset + 4;
          if (buffer.length < bodyStart + bodyLen) return;
          final body = buffer.sublist(bodyStart, bodyStart + bodyLen);
          buffer.clear();

          final response =
              _mockResponse(type, body, mockServerPortStatus);
          socket.add(response);
        });
      });
    });

    tearDown(() async {
      for (final s in connections) {
        s.destroy();
      }
      await server?.close();
      server = null;
    });

    test('c:ping 原样回显', () async {
      final client = ScaffoldingClient(
        InternetAddress.loopbackIPv4.address,
        server!.port,
      );
      expect(await client.ping(), isTrue);
    });

    test('c:server_port 解析大端 u16', () async {
      final client = ScaffoldingClient(
        InternetAddress.loopbackIPv4.address,
        server!.port,
      );
      expect(await client.serverPort(), 25565);
    });

    test('c:server_port 状态 32 转成可读错误', () async {
      mockServerPortStatus = 32;
      final client = ScaffoldingClient(
        InternetAddress.loopbackIPv4.address,
        server!.port,
      );
      await expectLater(
        client.serverPort(),
        throwsA(isA<ScaffoldingException>().having(
          (e) => e.message,
          'message',
          contains('尚未启动'),
        )),
      );
    });

    test('c:player_ping 心跳正常返回', () async {
      final client = ScaffoldingClient(
        InternetAddress.loopbackIPv4.address,
        server!.port,
      );
      await client.playerPing(
        name: 'tester',
        machineId: 'machine-abc',
        vendor: 'mc-workshop',
      );
    });

    test('默认超时 1.5 秒，失效中心不让界面白等 5 秒', () {
      // 房主的 hostname 端口过期（重复建房后很常见）时必然超时，
      // 5 秒的默认值会让联机页干等，且有房间码端口兜底，早失败早回退。
      final client = ScaffoldingClient(InternetAddress.loopbackIPv4.address, 1);
      expect(client.timeout, const Duration(milliseconds: 1500));
    });
  });
}

/// 模拟联机中心回包：uint8 状态 + uint32 体长 + 体。
List<int> _mockResponse(String type, List<int> body, int portStatus) {
  final responseBody = <int>[];
  var status = 0;
  switch (type) {
    case 'c:ping':
      responseBody.addAll(body);
    case 'c:server_port':
      if (portStatus == 32) {
        status = 32;
      } else {
        responseBody.addAll([0x63, 0xdd]); // 25565
      }
    case 'c:player_ping':
      break;
    default:
      status = 255;
      responseBody.addAll(utf8.encode('unknown protocol'));
  }
  return [
    status,
    (responseBody.length >> 24) & 0xff,
    (responseBody.length >> 16) & 0xff,
    (responseBody.length >> 8) & 0xff,
    responseBody.length & 0xff,
    ...responseBody,
  ];
}
