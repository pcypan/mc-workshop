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
          ],
        },
      }),
    );
  });

  tearDown(() => tmp.deleteSync(recursive: true));

  LaunchPlan build({String jar = '', String api = ''}) => buildLaunchPlan(
        LaunchSettings(
          minecraftDir: tmp.path,
          versionId: id,
          javaPath: 'java',
          skinJarPath: jar,
          skinApiRoot: api,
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
}
