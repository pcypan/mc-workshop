import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/easytier_service.dart';
import 'package:mc_localizer_flutter/easytier_panel.dart';

EasyTierPeerInfo _peer(String ip, String host) =>
    EasyTierPeerInfo(ipv4: ip, hostname: host);

void main() {
  group('加入房主世界的地址解析', () {
    test('房主连本机虚拟 IP', () {
      expect(
        resolveJoinAddress(
          isHost: true,
          selfIp: '10.126.1.1',
          centerIp: null,
          peers: const [],
          gamePort: 25565,
        ),
        '10.126.1.1:25565',
      );
    });

    test('房主还没拿到虚拟 IP 时返回 null（提示等待）', () {
      expect(
        resolveJoinAddress(
          isHost: true,
          selfIp: null,
          centerIp: null,
          peers: const [],
          gamePort: 25565,
        ),
        isNull,
      );
    });

    test('房客优先走联机中心', () {
      expect(
        resolveJoinAddress(
          isHost: false,
          selfIp: '10.126.1.2',
          centerIp: '10.126.1.1',
          peers: const [],
          gamePort: 25565,
        ),
        '10.126.1.1:25565',
      );
    });

    test('房客没发现联机中心时按 hostname 找房主节点', () {
      expect(
        resolveJoinAddress(
          isHost: false,
          selfIp: '10.126.1.2',
          centerIp: null,
          peers: [_peer('10.126.1.1', 'scaffolding-mc-server-38612')],
          gamePort: 25565,
        ),
        '10.126.1.1:25565',
      );
    });

    test('回归：房客只看到自己时返回 null，不能连自己的 IP', () {
      expect(
        resolveJoinAddress(
          isHost: false,
          selfIp: '10.126.1.2',
          centerIp: null,
          peers: [_peer('10.126.1.2', 'scaffolding-mc-server-38612')],
          gamePort: 25565,
        ),
        isNull,
      );
    });

    test('联机中心 IP 与本机相同时跳过，继续找房主节点', () {
      expect(
        resolveJoinAddress(
          isHost: false,
          selfIp: '10.126.1.2',
          centerIp: '10.126.1.2',
          peers: [_peer('10.126.1.1', 'scaffolding-mc-server-38612')],
          gamePort: 25565,
        ),
        '10.126.1.1:25565',
      );
    });

    test('房客 peers 里没有房主节点时返回 null', () {
      expect(
        resolveJoinAddress(
          isHost: false,
          selfIp: '10.126.1.2',
          centerIp: null,
          peers: [
            _peer('10.126.1.9', 'other-player'),
            _peer('10.126.1.8', 'another'),
          ],
          gamePort: 25566,
        ),
        isNull,
      );
    });
  });
}
