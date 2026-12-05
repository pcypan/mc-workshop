/// 账号身份与 LAN 联机降级的回归测试。
///
/// 背景：LAN 发现路径为了让游戏停在主菜单，会主动清空 joinAddress；
/// 旧实现只按 joinAddress 判断联机，于是「注释说要降级、代码却没降级」，
/// 房客仍被注入 authlib-injector，1 字节假签名被原版 LAN 服务端拒绝。
/// 这里把「只要属于联机就必须纯离线」钉死，并锁定正版的三种身份参数。
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/launcher/launch_plan.dart';

void main() {
  late Directory tmp;
  const id = '1.20.1';

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('account_lan_test');
    final versions = Directory(
            '${tmp.path}${Platform.pathSeparator}versions${Platform.pathSeparator}$id')
        ..createSync(recursive: true);
    File('${versions.path}${Platform.pathSeparator}$id.json').writeAsStringSync(
      jsonEncode({
        'id': id,
        'type': 'release',
        'mainClass': 'net.minecraft.client.main.Main',
        'arguments': {
          'jvm': ['-Dfoo=bar'],
          'game': [
            '--username',
            '\${auth_player_name}',
            '--userType',
            '\${user_type}',
            '--uuid',
            '\${auth_uuid}',
            '--accessToken',
            '\${auth_access_token}',
            '--xuid',
            '\${auth_xuid}',
          ],
        },
      }),
    );
  });

  tearDown(() => tmp.deleteSync(recursive: true));

  LaunchPlan build({
    String accountType = kAccountOffline,
    String username = 'Steve',
    String authUuid = '',
    String authAccessToken = '',
    String authPlayerName = '',
    String authXuid = '',
    String jar = '',
    String api = '',
    String joinAddress = '',
    bool joinViaLan = false,
  }) =>
      buildLaunchPlan(
        LaunchSettings(
          minecraftDir: tmp.path,
          versionId: id,
          javaPath: 'java',
          username: username,
          accountType: accountType,
          authUuid: authUuid,
          authAccessToken: authAccessToken,
          authPlayerName: authPlayerName,
          authXuid: authXuid,
          skinJarPath: jar,
          skinApiRoot: api,
          joinAddress: joinAddress,
          joinViaLan: joinViaLan,
        ),
        checkFiles: false,
      );

  String? argAfter(LaunchPlan p, String flag) {
    final i = p.gameArgs.indexOf(flag);
    if (i < 0 || i + 1 >= p.gameArgs.length) return null;
    return p.gameArgs[i + 1];
  }

  bool hasAgent(LaunchPlan p) =>
      p.jvmArgs.any((a) => a.startsWith('-javaagent:'));

  const jar = 'C:/authlib/authlib-injector.jar';
  const api = 'http://127.0.0.1:51234';

  group('离线账号', () {
    test('普通启动 + 配了皮肤：注入 agent，userType=mojang', () {
      final p = build(jar: jar, api: api);
      expect(hasAgent(p), isTrue);
      expect(argAfter(p, '--userType'), 'mojang');
      expect(argAfter(p, '--username'), 'Steve');
      expect(p.warnings.any((w) => w.contains('LAN')), isFalse);
    });

    test('LAN 发现：不注入 agent，退回 legacy，并给出提示', () {
      final p = build(jar: jar, api: api, joinViaLan: true);
      expect(hasAgent(p), isFalse);
      expect(argAfter(p, '--userType'), 'legacy');
      expect(
        p.warnings.any((w) => w.contains('LAN 联机已关闭皮肤注入')),
        isTrue,
      );
    });

    test('quickPlay 直连：同样不注入 agent', () {
      final p = build(jar: jar, api: api, joinAddress: '10.0.0.2:25565');
      expect(hasAgent(p), isFalse);
      expect(argAfter(p, '--userType'), 'legacy');
    });

    test('LAN 但没配皮肤：不注入也不报错', () {
      final p = build(joinViaLan: true);
      expect(hasAgent(p), isFalse);
      expect(argAfter(p, '--userType'), 'legacy');
      expect(p.warnings.any((w) => w.contains('LAN 联机已关闭皮肤注入')), isFalse);
    });
  });

  group('正版账号', () {
    const uuid = 'aaaabbbbccccddddeeeeffff00001111';
    const token = 'mc-access-token';

    test('普通启动：不注入 agent，userType=msa，参数用官方值', () {
      final p = build(
        accountType: kAccountMicrosoft,
        authUuid: uuid,
        authAccessToken: token,
        authPlayerName: 'Notch',
        authXuid: '2535400000000001',
        jar: jar,
        api: api,
      );
      expect(hasAgent(p), isFalse);
      expect(argAfter(p, '--userType'), 'msa');
      expect(argAfter(p, '--username'), 'Notch');
      expect(argAfter(p, '--uuid'), uuid);
      expect(argAfter(p, '--accessToken'), token);
      expect(argAfter(p, '--xuid'), '2535400000000001');
    });

    test('LAN 世界：仍走官方会话，皮肤披风正常', () {
      final p = build(
        accountType: kAccountMicrosoft,
        authUuid: uuid,
        authAccessToken: token,
        authPlayerName: 'Notch',
        jar: jar,
        api: api,
        joinViaLan: true,
      );
      expect(hasAgent(p), isFalse);
      expect(argAfter(p, '--userType'), 'msa');
      expect(argAfter(p, '--username'), 'Notch');
      expect(
        p.warnings.any((w) => w.contains('正版账号在 LAN 世界')),
        isTrue,
      );
    });

    test('token 不完整：整体降级离线身份，不把半截凭据塞进命令行', () {
      final p = build(
        accountType: kAccountMicrosoft,
        authPlayerName: 'Notch',
        jar: jar,
        api: api,
      );
      // 降级后就是普通离线账号：身份回到离线用户名，token 换成离线占位，
      // 配了离线皮肤时照常注入本地 agent（userType=mojang）。
      expect(argAfter(p, '--userType'), 'mojang');
      expect(argAfter(p, '--username'), 'Steve');
      expect(argAfter(p, '--accessToken'), isNot(token));
      expect(argAfter(p, '--xuid'), '0');
      expect(hasAgent(p), isTrue);
    });
  });
}
