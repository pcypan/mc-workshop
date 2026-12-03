/// 离线皮肤注入参数回归：不启用时命令行完全不变，启用时参数置顶且不被去重误删。
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/launcher/launch_plan.dart';

void main() {
  late Directory tmp;
  const id = '1.20.1';

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('skin_inject_test');
    final versions = Directory('${tmp.path}${Platform.pathSeparator}versions${Platform.pathSeparator}$id')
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
            '--clientId',
            '\${clientid}',
            '--xuid',
            '\${auth_xuid}',
          ],
        },
      }),
    );
  });

  tearDown(() => tmp.deleteSync(recursive: true));

  LaunchPlan build({
    String jar = '',
    String api = '',
    String joinAddress = '',
  }) =>
      buildLaunchPlan(
        LaunchSettings(
          minecraftDir: tmp.path,
          versionId: id,
          javaPath: 'java',
          skinJarPath: jar,
          skinApiRoot: api,
          joinAddress: joinAddress,
        ),
        checkFiles: false,
      );

  test('未启用皮肤时命令行不含 javaagent / side 参数', () {
    final plan = build();
    expect(plan.jvmArgs.any((a) => a.contains('authlib')), isFalse);
    expect(plan.jvmArgs.any((a) => a.contains('authlibinjector.side')), isFalse);
  });

  test('启用皮肤时 -javaagent 与 side 参数置于 JVM 参数最前', () {
    final plan = build(jar: r'C:\data\authlib.jar', api: 'http://127.0.0.1:12345');
    expect(plan.jvmArgs[0], '-javaagent:C:\\data\\authlib.jar=http://127.0.0.1:12345');
    expect(plan.jvmArgs[1], '-Dauthlibinjector.side=client');
    expect(plan.jvmArgs.length, plan.jvmArgs.toSet().length); // 无重复
  });

  test('jar 路径带空格时不内嵌双引号（交给 Process.start 处理，避免 JVM 崩溃）', () {
    final plan = build(jar: r'C:\my data\authlib.jar', api: 'http://127.0.0.1:1');
    // 内嵌引号会被 JVM 当成路径字符 → "Error opening zip file or JAR manifest missing"
    expect(plan.jvmArgs.first, '-javaagent:C:\\my data\\authlib.jar=http://127.0.0.1:1');
    expect(plan.jvmArgs.first, isNot(contains('"')));
  });

  test('缺任一皮肤参数时不注入（避免半配置启动失败）', () {
    expect(build(jar: 'a.jar').jvmArgs.any((a) => a.contains('javaagent')), isFalse);
    expect(build(api: 'http://x').jvmArgs.any((a) => a.contains('javaagent')), isFalse);
  });

  test('启用皮肤时 userType=mojang（agent 会改写为 msa 走 Yggdrasil 加载纹理）', () {
    final plan = build(jar: r'C:\data\authlib.jar', api: 'http://127.0.0.1:12345');
    // authlib-injector 的 AccountTypeTransformer 只匹配 `--userType mojang`
    // 并改写成 msa，客户端才会请求 profile/{uuid} 拿皮肤。传 legacy 时皮肤
    // 永远不生效（agent 日志完全正常也不加载纹理）。
    final i = plan.gameArgs.indexOf('--userType');
    expect(i, greaterThanOrEqualTo(0));
    expect(plan.gameArgs[i + 1], 'mojang');
  });

  test('未启用皮肤时 userType=legacy（纯离线不触发正版会话校验）', () {
    final plan = build();
    final i = plan.gameArgs.indexOf('--userType');
    expect(i, greaterThanOrEqualTo(0));
    expect(plan.gameArgs[i + 1], 'legacy');
  });

  test('联机时不注入 agent（纯离线走 LAN 发现的唯一成功组合）', () {
    final plan = build(
      jar: r'C:\data\authlib.jar',
      api: 'http://127.0.0.1:12345',
      joinAddress: '10.144.144.1:52642',
    );
    // 实机验证（13:14）：唯一成功组合是「LAN 发现路径 + 不注入 agent」。
    // agent 会由 ProfileKeyFilter 塞 1 字节假签名 AA==，被原版 LAN 服务端
    // 用硬编码 Mojang 公钥拒绝（Invalid signature for profile public key）；
    // profileKey=disabled 开关实测也挡不住该假签名。故联机一律禁 agent。
    expect(plan.jvmArgs.any((a) => a.startsWith('-javaagent:')), isFalse);
    expect(plan.jvmArgs.any((a) => a.contains('profileKey')), isFalse);
    expect(plan.warnings.any((w) => w.contains('关闭离线皮肤注入')), isTrue);
    // session 合法性仍由 32 位 hex token 保证。
    final at = plan.gameArgs.indexOf('--accessToken');
    expect(plan.gameArgs[at + 1], matches(RegExp(r'^[0-9a-f]{32}$')));
  });

  test('disableProfileKey 开关单独置位时同样禁用 agent（LAN 发现模式）', () {
    final plan = buildLaunchPlan(
      LaunchSettings(
        minecraftDir: tmp.path,
        versionId: id,
        javaPath: 'java',
        skinJarPath: r'C:\data\authlib.jar',
        skinApiRoot: 'http://127.0.0.1:12345',
        disableProfileKey: true,
      ),
      checkFiles: false,
    );
    expect(plan.jvmArgs.any((a) => a.startsWith('-javaagent:')), isFalse);
    expect(plan.warnings.any((w) => w.contains('关闭离线皮肤注入')), isTrue);
  });

  test('单人启动时正常注入 agent 换肤', () {
    final plan = build(jar: r'C:\data\authlib.jar', api: 'http://127.0.0.1:12345');
    expect(plan.jvmArgs.any((a) => a.startsWith('-javaagent:')), isTrue);
    expect(plan.jvmArgs.any((a) => a.contains('profileKey')), isFalse);
  });

  test('离线认证参数无连字符 token + xuid=0，且 accessToken 值不被去重误删', () {
    final plan = build();
    final g = plan.gameArgs;

    String val(String flag) {
      final i = g.indexOf(flag);
      return i >= 0 && i + 1 < g.length ? g[i + 1] : '';
    }

    final uuid = val('--uuid');
    final token = val('--accessToken');
    // uuid / token 都是无连字符 32 位 hex（MC 26.x session 校验要求）。
    expect(uuid, matches(RegExp(r'^[0-9a-f]{32}$')));
    expect(token, uuid);
    // accessToken 的值必须真的存在，不能被 dedupArgs 当成与 uuid 重复而删掉。
    // 若被删，g 里会出现 --accessToken 紧跟 --clientId 的错位。
    final at = g.indexOf('--accessToken');
    expect(g[at + 1], isNot('--clientId'));
    // 离线 xuid 必须是非空 '0'，否则 --xuid 后参数整体左移导致 Invalid session。
    expect(val('--xuid'), '0');
  });
}
