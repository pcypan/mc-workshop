import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/launcher/instance.dart';
import 'package:mc_localizer_flutter/launcher/launch_plan.dart';
import 'package:mc_localizer_flutter/launcher/launcher_store.dart';
import 'package:mc_localizer_flutter/launcher/multiplayer.dart';

void main() {
  group('服务器地址', () {
    test('规范化去掉协议头与路径', () {
      expect(
        MpServerStore.normalizeAddress('  https://mc.example.com:25565/path  '),
        'mc.example.com:25565',
      );
      expect(MpServerStore.normalizeAddress('mc.example.com'), 'mc.example.com');
    });

    test('校验端口与空白', () {
      expect(MpServerStore.validateAddress('mc.example.com:25565'), isNull);
      expect(MpServerStore.validateAddress('mc.example.com'), isNull);
      expect(MpServerStore.validateAddress(''), isNotEmpty);
      expect(MpServerStore.validateAddress('a b'), isNotEmpty);
      expect(MpServerStore.validateAddress('h:70000'), isNotEmpty);
      expect(MpServerStore.validateAddress('h:abc'), isNotEmpty);
      expect(MpServerStore.validateAddress('a:b:c'), isNotEmpty);
    });
  });

  group('服务器列表持久化', () {
    test('增删置顶并落盘后可重新读出', () {
      final tmp = Directory.systemTemp.createTempSync('mp_store');
      addTearDown(() {
        try {
          tmp.deleteSync(recursive: true);
        } catch (_) {}
      });
      final s = MpServerStore.load(tmp.path);
      s.add(MpServer(name: 'A', address: 'a.com'));
      s.add(MpServer(name: 'B', address: 'b.com:25566'));
      expect(s.servers.map((e) => e.name), ['B', 'A']);

      final again = MpServerStore.load(tmp.path);
      expect(again.servers.length, 2);
      expect(again.servers.first.name, 'B');

      s.touch(1); // 把 A 提到最前
      expect(s.servers.first.name, 'A');
      expect(s.servers.first.lastUsedMs, greaterThan(0));

      s.removeAt(0);
      expect(s.servers.length, 1);
      expect(MpServerStore.load(tmp.path).servers.first.name, 'B');
    });

    test('损坏的 json 不抛异常', () {
      final tmp = Directory.systemTemp.createTempSync('mp_bad');
      addTearDown(() {
        try {
          tmp.deleteSync(recursive: true);
        } catch (_) {}
      });
      File('${tmp.path}${Platform.pathSeparator}multiplayer.json')
          .writeAsStringSync('{bad json');
      expect(MpServerStore.load(tmp.path).servers, isEmpty);
    });
  });

  group('quickPlay 版本判断', () {
    test('1.20.2+ 支持，老版本不支持', () {
      expect(supportsQuickPlay('1.21.1'), isTrue);
      expect(supportsQuickPlay('1.20.4'), isTrue);
      expect(supportsQuickPlay('1.20.2'), isTrue);
      expect(supportsQuickPlay('1.20.1'), isFalse);
      expect(supportsQuickPlay('1.19.4'), isFalse);
      expect(supportsQuickPlay('24w10a'), isFalse);
    });

    test('2026 年份版本号（26.x+）支持 quickPlay，避免回退 server/port 停标题页', () {
      expect(supportsQuickPlay('26.3'), isTrue);
      expect(supportsQuickPlay('26.1.1'), isTrue);
      expect(supportsQuickPlay('27.0'), isTrue);
      expect(
        joinGameArgs('10.0.0.1:52642', '26.3'),
        ['--quickPlayMultiplayer', '10.0.0.1:52642'],
      );
    });

    test('新版本用 quickPlayMultiplayer，老版本回退 server/port', () {
      expect(
        joinGameArgs('mc.example.com:25565', '1.21.1'),
        ['--quickPlayMultiplayer', 'mc.example.com:25565'],
      );
      expect(
        joinGameArgs('mc.example.com:25566', '1.19.2'),
        ['--server', 'mc.example.com', '--port', '25566'],
      );
      expect(
        joinGameArgs('mc.example.com', '1.19.2'),
        ['--server', 'mc.example.com', '--port', '25565'],
      );
    });
  });

  group('联机配置指纹', () {
    test('同版本同模组得到同一哈希，改模组则不同', () {
      final tmp = Directory.systemTemp.createTempSync('mp_fp');
      addTearDown(() {
        try {
          tmp.deleteSync(recursive: true);
        } catch (_) {}
      });
      final mods = Directory('${tmp.path}${Platform.pathSeparator}mods')
        ..createSync();
      File('${mods.path}${Platform.pathSeparator}a.jar')
          .writeAsBytesSync(List<int>.filled(100, 1));
      File('${mods.path}${Platform.pathSeparator}b.jar')
          .writeAsBytesSync(List<int>.filled(200, 2));
      // 禁用模组不参与指纹
      File('${mods.path}${Platform.pathSeparator}old.jar.disabled')
          .writeAsBytesSync(List<int>.filled(300, 3));

      final inst = InstanceInfo(
        id: '1.21.1-NeoForge',
        dir: tmp.path,
        jsonPath: '',
        mcVersion: '1.21.1',
        loader: 'NeoForge',
        loaderVersion: '',
        type: 'release',
        javaMajor: 21,
        hasClientJar: true,
        hasAssetIndex: true,
        missingLibraries: 0,
        totalLibraries: 0,
        modsEnabled: 2,
        modsDisabled: 1,
        sizeBytes: 0,
        lastModified: null,
        isolatedMods: false,
      );
      final fp = buildFingerprint(inst, mods.path);
      expect(fp.modCount, 2);
      expect(fp.hash.length, 12);
      expect(fp.mcVersion, '1.21.1');

      final fp2 = buildFingerprint(inst, mods.path);
      expect(fp.hash, fp2.hash);

      // 加一个模组后哈希变化
      File('${mods.path}${Platform.pathSeparator}c.jar')
          .writeAsBytesSync(List<int>.filled(50, 4));
      expect(buildFingerprint(inst, mods.path).hash, isNot(fp.hash));
    });

    test('从分享文本里提取哈希比对', () {
      const fp = MpFingerprint(
        mcVersion: '1.21.1',
        loader: 'NeoForge',
        modCount: 5,
        hash: 'abcdef123456',
        modNames: [],
      );
      expect(fingerprintMatches(fp.shareText, 'abcdef123456'), isTrue);
      expect(fingerprintMatches(fp.shareText, 'ABCDEF123456'), isTrue);
      expect(fingerprintMatches(fp.shareText, '999999999999'), isFalse);
      expect(fingerprintMatches('没有哈希', '也没有'), isFalse);
    });
  });

  group('一键加入接线', () {
    test('launch settings 传递 joinAddress 到命令行', () {
      final s = LaunchSettings(
        minecraftDir: 'mc',
        versionId: '1.21.1',
        javaPath: 'java',
        joinAddress: 'mc.example.com:25565',
      );
      expect(s.joinAddress, 'mc.example.com:25565');
      expect(joinGameArgs(s.joinAddress, s.versionId).first,
          '--quickPlayMultiplayer');
    });

    test('LauncherStore 的 pendingJoinAddress 不写进 json', () {
      final tmp = Directory.systemTemp.createTempSync('mp_store2');
      addTearDown(() {
        try {
          tmp.deleteSync(recursive: true);
        } catch (_) {}
      });
      final st = LauncherStore.load(tmp.path);
      st.pendingJoinAddress = 'secret.example.com';
      final settings = st.toSettings('v', 'java');
      expect(settings.joinAddress, 'secret.example.com');
      st.save();
      final raw = jsonDecode(
        File(st.path).readAsStringSync(),
      ) as Map<String, dynamic>;
      expect(raw.containsKey('pendingJoinAddress'), isFalse);
    });

    test('LAN 发现联机标志不写 json，也不注入 joinAddress', () {
      final tmp = Directory.systemTemp.createTempSync('mp_store_lan');
      addTearDown(() {
        try {
          tmp.deleteSync(recursive: true);
        } catch (_) {}
      });
      final st = LauncherStore.load(tmp.path);
      // joinServer(viaLan: true) 的语义：地址只用于提示，不进启动参数。
      st.pendingJoinViaLan = true;
      st.pendingLanAddress = '10.144.144.1:52642';
      final settings = st.toSettings('v', 'java');
      expect(settings.joinAddress, isEmpty);
      expect(settings.disableProfileKey, isFalse);
      st.save();
      final raw = jsonDecode(
        File(st.path).readAsStringSync(),
      ) as Map<String, dynamic>;
      expect(raw.containsKey('pendingJoinViaLan'), isFalse);
      expect(raw.containsKey('pendingLanAddress'), isFalse);
    });
  });

  group('内网穿透清单', () {
    test('包含主流工具且都有官网', () {
      expect(kTunnelTools.length, greaterThanOrEqualTo(4));
      for (final t in kTunnelTools) {
        expect(t.name, isNotEmpty);
        expect(t.desc, isNotEmpty);
        expect(t.url, startsWith('https://'));
      }
    });
  });

  group('加入服务器预检', () {
    test('地址非法 → 返回中文原因', () {
      final r = preflightJoin(
        address: 'bad addr:99999',
        gameVersion: '1.21.1',
        hasInstance: true,
        offlineNickname: 'Alex',
      );
      expect(r, contains('服务器地址无效'));
    });

    test('无实例 → 返回中文原因', () {
      final r = preflightJoin(
        address: 'mc.example.com:25565',
        gameVersion: '1.21.1',
        hasInstance: false,
        offlineNickname: 'Alex',
      );
      expect(r, contains('还没有选好游戏实例'));
    });

    test('默认昵称 Steve → 提醒改昵称', () {
      final r = preflightJoin(
        address: 'mc.example.com:25565',
        gameVersion: '1.21.1',
        hasInstance: true,
        offlineNickname: 'Steve',
      );
      expect(r, contains('Steve'));
      expect(r, contains('昵称'));
    });

    test('旧版本 → 提醒回退传统参数', () {
      final r = preflightJoin(
        address: 'mc.example.com:25565',
        gameVersion: '1.12.2',
        hasInstance: true,
        offlineNickname: 'Alex',
      );
      expect(r, contains('回退'));
    });

    test('服务器版本不一致 → 提醒', () {
      final r = preflightJoin(
        address: 'mc.example.com:25565',
        gameVersion: '1.21.1',
        hasInstance: true,
        offlineNickname: 'Alex',
        serverVersion: '1.20.1',
      );
      expect(r, contains('版本可能不一致'));
    });

    test('全部通过 → 返回 null', () {
      expect(
        preflightJoin(
          address: 'mc.example.com:25565',
          gameVersion: '1.21.1',
          hasInstance: true,
          offlineNickname: 'Alex',
        ),
        isNull,
      );
    });
  });
}
