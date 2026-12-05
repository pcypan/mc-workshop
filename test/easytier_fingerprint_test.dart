import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/easytier_service.dart';

/// 覆盖「重复建房后房客永远进不来」的根因：core 被无条件复用。
///
/// 现场事故：22:43 建房（联机中心 58273），22:56 再建房（联机中心 63566）。
/// 第二次 start() 直接 return 旧 RPC，core 仍挂在 58273 那张网上；
/// 房客拿新房间码入的是另一张网，peers 里永远只有房主自己。
RoomCode _room({
  String networkName = 'mc-aaaa',
  String networkSecret = 'secret-1',
  int gamePort = 25565,
  String modFingerprint = '',
}) {
  return RoomCode(
    networkName: networkName,
    networkSecret: networkSecret,
    gamePort: gamePort,
    modFingerprint: modFingerprint,
  );
}

String _fp(
  RoomCode room, {
  String hostname = 'scaffolding-mc-server-58273',
  String rpcPortal = '127.0.0.1:15888',
  List<String>? extraNodes,
  EasyTierRelayConfig? relay,
  bool enableBroadcastRelay = false,
}) {
  return EasyTierController.easyTierConfigFingerprint(
    room: room,
    rpcPortal: rpcPortal,
    extraNodes: extraNodes,
    relay: relay,
    hostname: hostname,
    enableBroadcastRelay: enableBroadcastRelay,
  );
}

void main() {
  group('组网配置指纹', () {
    test('同一份配置反复计算指纹一致', () {
      final room = _room();
      expect(_fp(room), _fp(_room()));
    });

    test('换网络名要重启（房客会入到另一张网）', () {
      expect(_fp(_room(networkName: 'mc-aaaa')),
          isNot(_fp(_room(networkName: 'mc-bbbb'))));
    });

    test('换网络密钥要重启', () {
      expect(_fp(_room(networkSecret: 's1')),
          isNot(_fp(_room(networkSecret: 's2'))));
    });

    test('换 hostname 要重启（联机中心端口变了，房客按 hostname 找不到）', () {
      final room = _room();
      expect(_fp(room, hostname: 'scaffolding-mc-server-58273'),
          isNot(_fp(room, hostname: 'scaffolding-mc-server-63566')));
    });

    test('换 RPC 端口要重启（cli 会连到没人监听的地址）', () {
      final room = _room();
      expect(_fp(room, rpcPortal: '127.0.0.1:15888'),
          isNot(_fp(room, rpcPortal: '127.0.0.1:15889')));
    });

    test('换节点列表要重启', () {
      final room = _room();
      expect(_fp(room, extraNodes: const ['tcp://a:11010']),
          isNot(_fp(room, extraNodes: const ['tcp://b:11010'])));
    });

    test('开中继或改中继端口要重启（core 监听参数变了）', () {
      final room = _room();
      expect(
        _fp(room),
        isNot(_fp(room, relay: const EasyTierRelayConfig(enabled: true))),
      );
      expect(
        _fp(room, relay: const EasyTierRelayConfig(enabled: true, listenPort: 11010)),
        isNot(_fp(
          room,
          relay: const EasyTierRelayConfig(enabled: true, listenPort: 12020),
        )),
      );
    });

    test('广播中继开关要重启', () {
      final room = _room();
      expect(_fp(room, enableBroadcastRelay: false),
          isNot(_fp(room, enableBroadcastRelay: true)));
    });

    test('游戏端口变化**不**触发重启', () {
      // 房主每次「对局域网开放」端口都不同，靠嗅探同步给联机中心即可。
      // 若把 gamePort 纳入指纹，房子每次开店都会重启 core 把房客全踢掉。
      expect(_fp(_room(gamePort: 25565)), _fp(_room(gamePort: 51234)));
    });

    test('Mod 指纹变化**不**触发重启', () {
      expect(_fp(_room(modFingerprint: '')), _fp(_room(modFingerprint: 'abc123')));
    });

    test('字段拼接不会因分隔符产生碰撞', () {
      // 若用 '|' 拼接，hostname 里带竖线可能与相邻字段串味。
      final a = _fp(_room(networkName: 'mc-a\u0001x'));
      final b = _fp(_room(networkName: 'mc-a'));
      expect(a, isNot(b));
    });
  });

  group('core 复用判定', () {
    test('在跑且指纹一致 → 复用', () {
      expect(
        EasyTierController.canReuseCore(
          runningFingerprint: 'fp',
          nextFingerprint: 'fp',
          isRunning: true,
        ),
        isTrue,
      );
    });

    test('在跑但指纹不同 → 必须重启', () {
      expect(
        EasyTierController.canReuseCore(
          runningFingerprint: 'old',
          nextFingerprint: 'new',
          isRunning: true,
        ),
        isFalse,
      );
    });

    test('没在跑 → 不复用', () {
      expect(
        EasyTierController.canReuseCore(
          runningFingerprint: 'fp',
          nextFingerprint: 'fp',
          isRunning: false,
        ),
        isFalse,
      );
    });

    test('在跑但没有指纹（老进程/异常路径）→ 宁重启', () {
      expect(
        EasyTierController.canReuseCore(
          runningFingerprint: null,
          nextFingerprint: 'fp',
          isRunning: true,
        ),
        isFalse,
      );
      expect(
        EasyTierController.canReuseCore(
          runningFingerprint: '',
          nextFingerprint: 'fp',
          isRunning: true,
        ),
        isFalse,
      );
    });
  });
}
