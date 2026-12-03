import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/easytier_nodes.dart';

void main() {
  setUp(() => clearEasyTierNodeProbeCache());

  group('内置节点池', () {
    test('默认节点列表与池子一致、地址唯一且带来源说明', () {
      final addresses = kEasyTierNodePool.map((n) => n.address).toList();
      expect(addresses.length, addresses.toSet().length);
      expect(kEasyTierDefaultNodes.toSet(), addresses.toSet());
      for (final node in kEasyTierNodePool) {
        expect(node.address, matches(RegExp(r'^(tcp|udp)://')));
        expect(node.note, isNotEmpty);
      }
    });

    test('三类来源都有覆盖，且验证过的 IP 兜底节点在池中', () {
      final tiers = kEasyTierNodePool.map((n) => n.tier).toSet();
      expect(tiers, {
        EasyTierNodeTier.official,
        EasyTierNodeTier.verified,
        EasyTierNodeTier.community,
      });
      expect(
        kEasyTierDefaultNodes,
        contains('tcp://183.66.27.22:39409'),
      );
    });
  });

  group('单节点探测', () {
    test('本地监听端口可达并返回非 null 延迟', () async {
      final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close());
      final ms = await probeEasyTierNode(
        'tcp://127.0.0.1:${server.port}',
        const Duration(milliseconds: 500),
      );
      expect(ms, isNotNull);
      expect(ms! >= 0, isTrue);
    });

    test('无监听端口不可达', () async {
      final holder = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final port = holder.port;
      await holder.close();
      final ms = await probeEasyTierNode(
        'tcp://127.0.0.1:$port',
        const Duration(milliseconds: 200),
      );
      expect(ms, isNull);
    });

    test('非法地址直接判为不可达', () async {
      expect(await probeEasyTierNode('not a url'), isNull);
      expect(await probeEasyTierNode('tcp://:0'), isNull);
    });
  });

  group('健康排序与缓存', () {
    test('不注入 probe 时走真实探测，timeout 不会被误当命名参数', () async {
      // 回归：probeEasyTierNode 曾把 timeout 定义为命名参数，而 typedef 与
      // 调用处用位置参数，?? 推断退化让静态检查放过，运行时抛
      // NoSuchMethodError: Closure call with mismatched arguments。
      final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close());
      final address = 'tcp://127.0.0.1:${server.port}';
      final result = await sortEasyTierNodesByHealth(
        [address],
        timeout: const Duration(milliseconds: 500),
        useCache: false,
      );
      expect(result, [address]);
    });

    test('可达按延迟升序，不可达降权到末尾但不删除', () async {
      final result = await sortEasyTierNodesByHealth(
        ['tcp://slow:1', 'tcp://down:1', 'tcp://fast:1'],
        probe: (address, _) async {
          if (address == 'tcp://fast:1') return 5;
          if (address == 'tcp://slow:1') return 150;
          return null;
        },
      );
      expect(result, [
        'tcp://fast:1',
        'tcp://slow:1',
        'tcp://down:1',
      ]);
    });

    test('同延迟按来源层级排序：官方 > 实测 > 社区', () async {
      final result = await sortEasyTierNodesByHealth(
        [
          'tcp://public.easytier.top:11010',
          'tcp://183.66.27.22:39409',
          'tcp://public.easytier.cn:11010',
        ],
        probe: (_, _) async => 20,
      );
      expect(result, [
        'tcp://public.easytier.cn:11010',
        'tcp://183.66.27.22:39409',
        'tcp://public.easytier.top:11010',
      ]);
    });

    test('pinFirst 保留房主中继端点首位且不参与探测', () async {
      var calls = 0;
      final result = await sortEasyTierNodesByHealth(
        ['tcp://host-relay:1', 'tcp://fast:2', 'tcp://slow:2'],
        pinFirst: true,
        probe: (address, _) async {
          calls++;
          return address.contains('fast') ? 1 : 100;
        },
      );
      expect(result.first, 'tcp://host-relay:1');
      expect(calls, 2);
    });

    test('去重并过滤空白项', () async {
      final result = await sortEasyTierNodesByHealth(
        ['tcp://a:1', '', '   ', 'tcp://a:1', 'tcp://b:1'],
        probe: (_, _) async => 10,
      );
      expect(result.length, 2);
      expect(result, contains('tcp://a:1'));
      expect(result, contains('tcp://b:1'));
    });

    test('TTL 缓存：第二次调用不重复探测，可强制重探', () async {
      var calls = 0;
      Future<int?> fake(String address, Duration timeout) async {
        calls++;
        return 10;
      }
      final addresses = ['tcp://cache-a:1', 'tcp://cache-b:1'];
      await sortEasyTierNodesByHealth(addresses, probe: fake);
      expect(calls, 2);
      await sortEasyTierNodesByHealth(addresses, probe: fake);
      expect(calls, 2, reason: '缓存命中不应再次探测');
      await sortEasyTierNodesByHealth(addresses, probe: fake, useCache: false);
      expect(calls, 4, reason: 'useCache=false 应强制重探');
    });

    test('探测失败也进缓存，避免反复探测 NXDomain 域名', () async {
      var calls = 0;
      Future<int?> fake(String address, Duration timeout) async {
        calls++;
        return null;
      }
      final addresses = ['tcp://fail-cache:1'];
      await sortEasyTierNodesByHealth(addresses, probe: fake);
      await sortEasyTierNodesByHealth(addresses, probe: fake);
      expect(calls, 1);
    });

    test('空候选列表返回空', () async {
      expect(await sortEasyTierNodesByHealth([]), isEmpty);
      expect(await sortEasyTierNodesByHealth(['', '  ']), isEmpty);
    });
  });
}
