// log4j 配置缺失时不注入 -Dlog4j.configurationFile：1.12.2 自包含整合包的
// 实例 assets/log_configs 常为空，注入不存在路径会让 log4j 退回默认配置，
// INFO 日志全丢、logs/latest.log 不生成（launch-smoke 实测因此误判没进主菜单）。
import 'dart:convert';
import 'dart:io';

import 'package:mc_localizer_flutter/launcher/launch_plan.dart';
import 'package:test/test.dart';

void main() {
  late Directory tmp;
  const id = '1.12.2';
  final sep = Platform.pathSeparator;

  void writeVersionJson() {
    final dir = Directory('${tmp.path}${sep}versions$sep$id')
      ..createSync(recursive: true);
    File('${dir.path}$sep$id.json').writeAsStringSync(
      jsonEncode({
        'id': id,
        'mainClass': 'net.minecraft.client.main.Main',
        'logging': {
          'client': {
            'argument': r'-Dlog4j.configurationFile=${path}',
            'file': {'id': 'client-1.12.xml'},
          },
        },
      }),
    );
  }

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('mc_log4j');
    writeVersionJson();
  });
  tearDown(() {
    try {
      tmp.deleteSync(recursive: true);
    } catch (_) {}
  });

  List<String> planJvmArgs() => buildLaunchPlan(
        LaunchSettings(minecraftDir: tmp.path, versionId: id, javaPath: 'java'),
        checkFiles: false,
      ).jvmArgs;

  test('log4j 配置文件不存在 → 不注入该参数，交给 jar 自带配置', () {
    final args = planJvmArgs();
    expect(
      args.any((a) => a.contains('-Dlog4j.configurationFile')),
      isFalse,
      reason: args.join(' '),
    );
  });

  test('log4j 配置文件存在 → 照常注入', () {
    final cfgDir = Directory(
      '${tmp.path}${sep}assets${sep}log_configs',
    )..createSync(recursive: true);
    final cfg = File('${cfgDir.path}${sep}client-1.12.xml')
      ..writeAsStringSync('<Configuration/>');
    final args = planJvmArgs();
    expect(
      args.any(
        (a) => a.startsWith('-Dlog4j.configurationFile=') && a.contains(cfg.path),
      ),
      isTrue,
      reason: args.join(' '),
    );
  });
}
