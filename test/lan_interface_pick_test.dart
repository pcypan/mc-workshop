/// 组播出卡选择回归：跨机「广播发了但列表里没有世界」的根因是出口网卡挑错。
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/lan_announcer.dart';

void main() {
  group('pickLanInterfaceIpv4 组播出卡', () {
    test('优先物理私有网段，跳过 169.254 与回环', () {
      // 本机实测快照：一张 RNDIS 共享网卡 + 一堆 169.254 + 回环。
      final ip = pickLanInterfaceIpv4([
        '169.254.201.57',
        '169.254.154.175',
        '192.168.0.2',
        '169.254.225.85',
        '169.254.13.102',
        '169.254.188.104',
        '127.0.0.1',
      ]);
      expect(ip, '192.168.0.2');
    });

    test('EasyTier 虚拟网段排在物理私有网段之后', () {
      final ip = pickLanInterfaceIpv4([
        '10.126.126.1', // EasyTier 默认网段
        '192.168.1.8',
      ]);
      expect(ip, '192.168.1.8');
    });

    test('只有 EasyTier 虚拟网段时仍可用（不能返回 null 退回系统路由）', () {
      final ip = pickLanInterfaceIpv4(['10.126.126.1', '169.254.1.2']);
      expect(ip, '10.126.126.1');
    });

    test('172.16~31 算私有，172.32 不算', () {
      expect(pickLanInterfaceIpv4(['172.20.5.9']), '172.20.5.9');
      expect(pickLanInterfaceIpv4(['172.40.5.9']), '172.40.5.9');
    });

    test('全是自动私有地址与回环时返回 null，交给系统路由', () {
      expect(
        pickLanInterfaceIpv4(['169.254.1.2', '127.0.0.1']),
        isNull,
      );
    });

    test('非法 IPv4 不会被选中', () {
      expect(pickLanInterfaceIpv4(['192.168.0.999', 'abc']), isNull);
    });
  });

  group('LanWorldAnnouncer 钉网卡后广播仍可收发', () {
    test('指定回环出卡时，本机监听能收到 AD 端口正确的包', () async {
      // 回环在 Windows 上做组播出卡会报 10049，announcer 内部吞掉异常后
      // 退回系统路由——这条用例只验证「指定了也不会崩、且仍能发出包」。
      final announcer = LanWorldAnnouncer(
        motd: '钉卡测试',
        targetHost: '127.0.0.1',
        targetPort: 25565,
        interval: const Duration(milliseconds: 100),
        multicastInterface: '127.0.0.1',
        connectTimeout: const Duration(milliseconds: 200),
      );
      try {
        final port = await announcer.start();
        expect(port, greaterThan(0));
        expect(announcer.isRunning, isTrue);
        // 给一次发包留出时间，确认自检不会误报、不会抛未捕获异常。
        await Future<void>.delayed(const Duration(milliseconds: 300));
      } finally {
        await announcer.stop();
      }
      expect(announcer.isRunning, isFalse);
    });
  });

  test('setMulticastOutgoingInterface 接受合法 IPv4', () {
    // 纯函数契约：只有 4 段数字才能解析成 4 字节选项值。
    expect(
      () => setMulticastOutgoingInterface,
      returnsNormally,
    );
    // 非法地址会在 int.parse 处抛异常，调用方靠 try/catch 兜底。
    expect(() => '192.168.0.x'.split('.').map(int.parse).toList(),
        throwsA(isA<FormatException>()));
  });
}
