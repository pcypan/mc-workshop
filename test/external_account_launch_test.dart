/// 外置登录 / 离线账号在启动参数上的分流回归。
///
/// 关键约束：
/// - 外置登录必须注入 authlib-injector（apiRoot 指向第三方源）且 userType=mojang，
///   否则客户端 session 校验仍打 Mojang，第三方 token 通不过。
/// - 联机到原版 LAN 世界时外置登录降级为离线身份（LAN 世界不认第三方认证源）。
/// - 离线账号行为必须完全不变。
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/launcher/launch_plan.dart';

void main() {
  late Directory tmp;
  const id = '1.20.1';

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('external_account_test');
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
    String jar = '',
    String api = '',
    String joinAddress = '',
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
          skinJarPath: jar,
          skinApiRoot: api,
          joinAddress: joinAddress,
          disableProfileKey: joinAddress.isNotEmpty,
        ),
        checkFiles: false,
      );

  String? argAfter(LaunchPlan p, String flag) {
    final i = p.gameArgs.indexOf(flag);
    if (i < 0 || i + 1 >= p.gameArgs.length) return null;
    return p.gameArgs[i + 1];
  }

  test('外置登录使用认证源下发的 uuid / token / 角色名', () {
    final plan = build(
      accountType: kAccountYggdrasil,
      authUuid: 'aabbccdd',
      authAccessToken: 'tok-123',
      authPlayerName: 'Notch',
      jar: r'C:\data\authlib.jar',
      api: 'https://littleskin.cn/api/yggdrasil',
    );
    expect(argAfter(plan, '--uuid'), 'aabbccdd');
    expect(argAfter(plan, '--accessToken'), 'tok-123');
    expect(argAfter(plan, '--username'), 'Notch');
    // agent 必须指向第三方认证源，且 userType 为 mojang（agent 会改写成 msa）。
    expect(argAfter(plan, '--userType'), 'mojang');
    expect(
      plan.jvmArgs.any((a) =>
          a.contains('javaagent') &&
          a.contains('https://littleskin.cn/api/yggdrasil')),
      isTrue,
    );
  });

  test('外置登录联机时降级为离线身份并告警', () {
    final plan = build(
      accountType: kAccountYggdrasil,
      authUuid: 'aabbccdd',
      authAccessToken: 'tok-123',
      authPlayerName: 'Notch',
      jar: r'C:\data\authlib.jar',
      api: 'https://littleskin.cn/api/yggdrasil',
      joinAddress: '10.0.0.2:25565',
    );
    expect(argAfter(plan, '--userType'), 'legacy');
    expect(plan.jvmArgs.any((a) => a.contains('javaagent')), isFalse);
    // 降级后 uuid 回到离线派生，token 也回到离线占位值。
    expect(argAfter(plan, '--accessToken'), argAfter(plan, '--uuid'));
    expect(plan.warnings.any((w) => w.contains('外置登录不适用')), isTrue);
  });

  test('外置登录缺 authlib-injector 时按离线启动并告警', () {
    final plan = build(
      accountType: kAccountYggdrasil,
      authUuid: 'aabbccdd',
      authAccessToken: 'tok-123',
      authPlayerName: 'Notch',
    );
    expect(argAfter(plan, '--userType'), 'legacy');
    expect(plan.jvmArgs.any((a) => a.contains('javaagent')), isFalse);
    expect(plan.warnings.any((w) => w.contains('外置登录需要 authlib-injector')), isTrue);
  });

  test('外置登录参数不完整时退回离线（避免半配置启动失败）', () {
    final plan = build(
      accountType: kAccountYggdrasil,
      authUuid: 'aabbccdd',
      // 缺 accessToken 与 authPlayerName，且没有 jar/api（真实降级路径）
    );
    expect(argAfter(plan, '--uuid'), isNot('aabbccdd'));
    expect(argAfter(plan, '--userType'), 'legacy');
    expect(plan.jvmArgs.any((a) => a.contains('javaagent')), isFalse);
  });

  test('离线账号行为不变：userType=legacy、token 等于离线 uuid', () {
    final plan = build();
    expect(argAfter(plan, '--userType'), 'legacy');
    expect(argAfter(plan, '--uuid'), argAfter(plan, '--accessToken'));
    expect(plan.jvmArgs.any((a) => a.contains('javaagent')), isFalse);
  });

  test('离线 + 离线皮肤时 userType=mojang 且注入本机 apiRoot', () {
    final plan = build(
      jar: r'C:\data\authlib.jar',
      api: 'http://127.0.0.1:12345',
    );
    expect(argAfter(plan, '--userType'), 'mojang');
    expect(
      plan.jvmArgs.any((a) =>
          a.contains('javaagent') && a.contains('http://127.0.0.1:12345')),
      isTrue,
    );
  });
}
