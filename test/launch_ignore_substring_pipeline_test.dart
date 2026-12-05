/// 老版 BootstrapLauncher（< 0.1.17）ignoreList 子串匹配的端到端回归。
///
/// 老 BSL 拿每个 token 去 contains 整个 classpath 路径。临时目录名带 asm，
/// 所有库路径都含 asm，一旦保留裸 token，food 这类无关库也会被忽略。
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/launcher/launch_plan.dart';

const _id = '1.18.2-forge-40.2.0';

String get _sep => Platform.pathSeparator;

void _touch(Directory mc, String rel) {
  final f = File('${mc.path}$_sep${rel.replaceAll('/', _sep)}');
  f.parent.createSync(recursive: true);
  if (!f.existsSync()) f.writeAsBytesSync(const [1]);
}

void main() {
  test('老 BSL：模糊 token 展开成具体库，路径同名无关库不被误伤', () {
    // 目录名含 asm，classpath 每一项都带 asm 子串 —— 正是老 BSL 的雷区。
    final mc = Directory.systemTemp.createTempSync('mcw_asm_');
    addTearDown(() => mc.deleteSync(recursive: true));

    final json = {
      'id': _id,
      'type': 'release',
      'mainClass': 'cpw.mods.bootstraplauncher.BootstrapLauncher',
      'jar': '1.18.2',
      'assets': '1.18',
      'assetIndex': {'id': '1.18', 'size': 1},
      'libraries': [
        {'name': 'cpw.mods:bootstraplauncher:0.1.12'},
        {'name': 'net.minecraftforge:securejarhandler:1.0.9'},
        {'name': 'org.ow2.asm:asm:9.1'},
        // 名称与 ignoreList 的任何 token 都无关，只是路径里带 asm。
        {'name': 'com.example:food:1.0'},
      ],
      'arguments': {
        'jvm': [
          // ${version_name} 会展开成 _id，与真实 jar（1.18.2.jar）不同名。
          '-DignoreList=asm,securejarhandler,${r'${version_name}'}.jar',
        ],
        'game': ['--version', r'${version_name}'],
      },
    };
    final vdir = Directory('${mc.path}${_sep}versions$_sep$_id')
      ..createSync(recursive: true);
    File('${vdir.path}$_sep$_id.json')
        .writeAsStringSync(jsonEncode(json));
    _touch(mc, 'versions/1.18.2/1.18.2.jar');
    _touch(mc, 'libraries/cpw/mods/bootstraplauncher/0.1.12/'
        'bootstraplauncher-0.1.12.jar');
    _touch(mc, 'libraries/net/minecraftforge/securejarhandler/1.0.9/'
        'securejarhandler-1.0.9.jar');
    _touch(mc, 'libraries/org/ow2/asm/asm/9.1/asm-9.1.jar');
    _touch(mc, 'libraries/com/example/food/1.0/food-1.0.jar');

    final plan = buildLaunchPlan(LaunchSettings(
      minecraftDir: mc.path,
      versionId: _id,
      javaPath: 'java.exe',
    ), checkFiles: false);

    expect(plan.mainClass, 'cpw.mods.bootstraplauncher.BootstrapLauncher');
    final raw = plan.jvmArgs
        .firstWhere((a) => a.startsWith('-DignoreList='));
    final entries = raw.substring('-DignoreList='.length).split(',');

    // 主 jar 与真正命中的两个库在列表里
    expect(entries.any((e) => e.endsWith('1.18.2.jar')), isTrue);
    expect(entries.any((e) => e.endsWith('asm-9.1.jar')), isTrue);
    expect(entries.any((e) => e.endsWith('securejarhandler-1.0.9.jar')), isTrue);
    // 只是路径含 asm 的无关库不能进去
    expect(entries.any((e) => e.endsWith('food-1.0.jar')), isFalse);
    // 裸 token 必须消失
    expect(entries, isNot(contains('asm')));
    expect(entries, isNot(contains('securejarhandler')));
    // 错误的 ${version_name}.jar 展开结果也不该留下
    expect(entries.any((e) => e == '$_id.jar'), isFalse);
  });

  test('新版 BSL：只补真实 jar 名，不改动其它条目', () {
    final mc = Directory.systemTemp.createTempSync('mcw_bsl_');
    addTearDown(() => mc.deleteSync(recursive: true));

    final json = {
      'id': _id,
      'mainClass': 'cpw.mods.bootstraplauncher.BootstrapLauncher',
      'jar': '1.18.2',
      'assets': '1.18',
      'assetIndex': {'id': '1.18', 'size': 1},
      'libraries': [
        {'name': 'cpw.mods:bootstraplauncher:1.1.2'},
        {'name': 'org.ow2.asm:asm:9.1'},
      ],
      'arguments': {
        'jvm': ['-DignoreList=asm,${r'${version_name}'}.jar'],
        'game': ['--version', r'${version_name}'],
      },
    };
    final vdir = Directory('${mc.path}${_sep}versions$_sep$_id')
      ..createSync(recursive: true);
    File('${vdir.path}$_sep$_id.json').writeAsStringSync(jsonEncode(json));
    _touch(mc, 'versions/1.18.2/1.18.2.jar');

    final plan = buildLaunchPlan(LaunchSettings(
      minecraftDir: mc.path,
      versionId: _id,
      javaPath: 'java.exe',
    ), checkFiles: false);
    final raw =
        plan.jvmArgs.firstWhere((a) => a.startsWith('-DignoreList='));
    expect(raw, '-DignoreList=asm,$_id.jar,1.18.2.jar');
  });
}
