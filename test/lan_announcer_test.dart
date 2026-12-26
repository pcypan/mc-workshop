/// 房客端 LAN 伪造广播：地址解析、包体格式、TCP 代理真实往返。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/lan_announcer.dart';

void main() {
  group('parseHostPort 联机地址解析', () {
    test('IPv4 + 端口', () {
      final p = parseHostPort('10.144.144.1:52642');
      expect(p, isNotNull);
      expect(p!.host, '10.144.144.1');
      expect(p.port, 52642);
    });

    test('主机名 + 端口 + 前后空白', () {
      final p = parseHostPort('  scaffolding-mc-server-12345:25565  ');
      expect(p?.host, 'scaffolding-mc-server-12345');
      expect(p?.port, 25565);
    });

    test('CIDR 后缀被剥离，host 是裸 IP（昨晚日志里的实际地址）', () {
      final p = parseHostPort('10.126.126.2/24:25565');
      expect(p?.host, '10.126.126.2');
      expect(p?.port, 25565);
    });

    test('CIDR 带空白仍能解析，主机名不受影响', () {
      final p = parseHostPort('  10.126.126.1/24 : 52642');
      expect(p?.host, '10.126.126.1');
      expect(p?.port, 52642);
      expect(
        parseHostPort('scaffolding-mc-server-12345:25565')?.host,
        'scaffolding-mc-server-12345',
      );
    });

    test('非法格式返回 null', () {
      for (final s in [
        '',
        '10.0.0.1',
        ':1234',
        '10.0.0.1:',
        '10.0.0.1:x',
        '10.0.0.1:0',
        '10.0.0.1:65536',
      ]) {
        expect(parseHostPort(s), isNull, reason: s);
      }
    });
  });

  group('LAN 广播包体', () {
    test('buildLanAnnouncement 生成规范格式', () {
      expect(
        buildLanAnnouncement('房主世界', 52772),
        '[MOTD]房主世界[/MOTD][AD]52772[/AD]',
      );
    });

    test('parseLanAnnouncement 正确解出 MOTD 与端口', () {
      final p = parseLanAnnouncement('[MOTD]778_ - 新的世界[/MOTD][AD]52772[/AD]');
      expect(p?.motd, '778_ - 新的世界');
      expect(p?.port, 52772);
    });

    test('前后有多余字符仍可解析（客户端宽松口径）', () {
      final p = parseLanAnnouncement('xx[MOTD]世界[/MOTD][AD]25565[/AD]tail');
      expect(p?.motd, '世界');
      expect(p?.port, 25565);
    });

    test('非法包体返回 null', () {
      for (final s in [
        '',
        '[MOTD]x[/MOTD]',
        '[AD]123[/AD]',
        '[MOTD]x[/MOTD][AD]0[/AD]',
      ]) {
        expect(parseLanAnnouncement(s), isNull, reason: s);
      }
    });

    test('encode/decode 走 UTF-8，中文 MOTD 不出现乱码', () {
      // 历史缺陷：用 String.fromCharCodes(bytes) 解码会把 UTF-8 字节当码点，
      // 中文 MOTD 解出来是「æ¢éä¸ç」这种 mojibake。
      final bytes = encodeLanAnnouncement('MC汉化启动器 · 房主世界', 56169);
      final p = decodeLanAnnouncement(bytes);
      expect(p?.motd, 'MC汉化启动器 · 房主世界');
      expect(p?.port, 56169);
      expect(p!.motd.contains('æ'), isFalse);
    });

    test('非法字节序列不抛异常（按替换字符处理）', () {
      final bad = <int>[
        ...utf8.encode('[MOTD]'),
        0xff,
        0xfe,
        ...utf8.encode('[/MOTD][AD]25565[/AD]'),
      ];
      final p = decodeLanAnnouncement(bad);
      expect(p?.port, 25565);
    });

    test('本启动器伪造的房主世界 MOTD 会被端口嗅探排除', () {
      expect(isFakeLanAnnouncementMotd(kLanAnnouncerMotd), isTrue);
      expect(isFakeLanAnnouncementMotd('MC汉化启动器 · 房主世界'), isTrue);
      expect(isFakeLanAnnouncementMotd('778_ - 新的世界'), isFalse);
    });

    test('build 与 parse 往返一致（含中文 MOTD）', () {
      final payload = buildLanAnnouncement('模组工坊 · 房主世界', 33333);
      final p = parseLanAnnouncement(payload);
      expect(p?.motd, '模组工坊 · 房主世界');
      expect(p?.port, 33333);
    });
  });

  group('LanWorldAnnouncer TCP 代理', () {
    test('本机端口收到连接后转发到目标服务端并双向回显', () async {
      // 目标「房主」服务端：收到什么就回什么。
      final host = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final received = Completer<String>();
      host.listen((sock) {
        sock.listen((data) {
          sock.add(data); // echo
          if (!received.isCompleted) {
            received.complete(String.fromCharCodes(data));
          }
        });
      });

      final announcer = LanWorldAnnouncer(
        motd: '测试世界',
        targetHost: '127.0.0.1',
        targetPort: host.port,
        interval: const Duration(milliseconds: 100),
      );
      late int localPort;
      try {
        localPort = await announcer.start();
        expect(announcer.isRunning, isTrue);
        expect(localPort, greaterThan(0));
        expect(announcer.localProxyPort, localPort);

        final client = await Socket.connect(
          InternetAddress.loopbackIPv4,
          localPort,
        );
        client.add('hello'.codeUnits);
        final echo = await client.first.timeout(const Duration(seconds: 3));
        expect(String.fromCharCodes(echo), 'hello');
        expect(
          await received.future.timeout(const Duration(seconds: 3)),
          'hello',
        );
        client.destroy();
      } finally {
        await announcer.stop();
        await host.close();
      }
      expect(announcer.isRunning, isFalse);
    });

    test('stop 可重复调用且清理后 isRunning=false', () async {
      final announcer = LanWorldAnnouncer(
        motd: 'x',
        targetHost: '127.0.0.1',
        targetPort: 65535,
        interval: const Duration(milliseconds: 50),
      );
      await announcer.start();
      await announcer.stop();
      await announcer.stop();
      expect(announcer.isRunning, isFalse);
    });

    test('EasyTier 映射模式：用外部端口广播、不建内置代理、退出时清理一次', () async {
      var stopCalls = 0;
      final announcer = LanWorldAnnouncer(
        motd: 'ET 映射世界',
        targetHost: '127.0.0.1',
        targetPort: 25565,
        interval: const Duration(milliseconds: 50),
        useBuiltInProxy: false,
        externalPort: 35781,
        onStop: () async {
          stopCalls++;
        },
      );
      final port = await announcer.start();
      expect(port, 35781);
      expect(announcer.localProxyPort, 35781);
      expect(announcer.isRunning, isTrue);
      await announcer.stop();
      await announcer.stop();
      expect(stopCalls, 1, reason: 'stop 幂等，映射清理回调只能执行一次');
      expect(announcer.isRunning, isFalse);
    });

    test('EasyTier 映射模式缺少外部端口时抛错', () async {
      final announcer = LanWorldAnnouncer(
        motd: 'x',
        targetHost: '127.0.0.1',
        targetPort: 25565,
        useBuiltInProxy: false,
      );
      expect(announcer.start(), throwsStateError);
    });
  });
}
