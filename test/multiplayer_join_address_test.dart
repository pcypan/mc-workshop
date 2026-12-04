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

  group('房间成员过滤（自身 / 公共节点不算成员）', () {
    test('仅自身 + 公共服务器时没有成员', () {
      // 回归：easyTier-cli peer 必带 cost=Local 的自己和 PublicServer_*，
      // 旧逻辑用 _peers.isEmpty 判断，刚建房就误报「成员已进房间」。
      final peers = [
        EasyTierPeerInfo(
          ipv4: '10.126.126.2',
          hostname: 'LAPTOP-MUFOIT46',
          path: 'Local',
        ),
        EasyTierPeerInfo(
          ipv4: '',
          hostname: 'PublicServer_Zkitefly-Easytier',
          path: 'p2p',
        ),
      ];
      expect(roomMembers(peers), isEmpty);
    });

    test('真正的房客保留，自身与公共节点被排除', () {
      final peers = [
        EasyTierPeerInfo(
          ipv4: '10.126.126.2',
          hostname: 'LAPTOP-MUFOIT46',
          path: 'Local',
        ),
        EasyTierPeerInfo(
          ipv4: '',
          hostname: 'PublicServer_Zkitefly-Easytier',
          path: 'p2p',
        ),
        EasyTierPeerInfo(
          ipv4: '10.126.126.1',
          hostname: 'XCQ',
          path: 'p2p',
        ),
      ];
      final members = roomMembers(peers);
      expect(members, hasLength(1));
      expect(members.single.hostname, 'XCQ');
    });

    test('本机顶着 scaffolding-mc-server- 前缀、cost 非 local 时按 IP 排除自身', () {
      // 回归 1.7.13 实测：开启联机中心后，本机 hostname 变成
      // scaffolding-mc-server-51437（不再是机器名）。若某版本 peer 行
      // cost 不是 Local，仅靠 isSelf 会漏过滤，误报「成员已进房间」。
      final peers = [
        EasyTierPeerInfo(
          ipv4: '10.126.126.1',
          hostname: 'scaffolding-mc-server-51437',
          path: 'p2p',
        ),
        EasyTierPeerInfo(
          ipv4: '',
          hostname: 'PublicServer_Zkitefly-Easytier',
          path: 'p2p',
        ),
      ];
      expect(roomMembers(peers, selfIp: '10.126.126.1'), isEmpty);
      // 没传 selfIp 时，cost=p2p 的这行仍会被算成成员——正是加固前的行为。
      expect(roomMembers(peers), hasLength(1));
    });

    test('selfIp 带 CIDR 后缀也能排除自身', () {
      final peers = [
        EasyTierPeerInfo(
          ipv4: '10.126.126.1',
          hostname: 'scaffolding-mc-server-51437',
          path: 'p2p',
        ),
      ];
      expect(roomMembers(peers, selfIp: '10.126.126.1/24'), isEmpty);
    });

    test('isSelf / isPublicNode 判定大小写不敏感', () {
      expect(
        EasyTierPeerInfo(hostname: 'me', path: 'local').isSelf,
        isTrue,
      );
      expect(
        EasyTierPeerInfo(hostname: 'publicserver_test', path: 'p2p').isPublicNode,
        isTrue,
      );
      expect(
        EasyTierPeerInfo(hostname: 'XCQ', path: 'p2p').isPublicNode,
        isFalse,
      );
    });
  });
}
