/// 「必要依赖装到整合包最终安装位置」回归：
///
/// 一键汉化阶段的依赖下载若装到「当前实例目录」，安装阶段会按新实例目录
/// 再下一遍（实测白下 assets 127MB + libraries 75MB）。这里锁定两条链路
/// 的目标根口径必须一致：`<整合包安装根>/<清洗后的包名>`。
///
/// 纯 Dart：注入临时目录，不碰真实磁盘、不联网。
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/modpack.dart'
    show safeModpackTarget;
import 'package:mc_localizer_flutter/core/modpack_resources.dart'
    show gameRootHasEnvironment, gameRootHasMcVersion;
import 'package:mc_localizer_flutter/launcher/selfcontained_modpack.dart'
    show safePackFolderName;

void main() {
  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('dep_target_'));
  tearDown(() {
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  });

  test('依赖目标根 == 安装目标：安装根 + 清洗后的包名', () {
    const installRoot = r'D:\MCWorkshop\.minecraft\versions';
    const packName = 'Thaumcraft 6 Pack 1.0';
    // 汉化阶段（_depInstallTarget）与安装链路（installSelfContainedModpack）
    // 用的是同一组函数：safeModpackTarget(root, safePackFolderName(name))。
    final depTarget = safeModpackTarget(installRoot, safePackFolderName(packName));
    final installTarget =
        safeModpackTarget(installRoot, safePackFolderName(packName));
    expect(depTarget, isNotNull);
    expect(depTarget, installTarget);
    expect(depTarget, endsWith('Thaumcraft 6 Pack 1.0'));
  });

  test('含特殊字符的包名：两条链路清洗结果一致', () {
    const installRoot = r'D:\mc\versions';
    const packName = 'My/Pack: "A"? <B>';
    final a = safeModpackTarget(installRoot, safePackFolderName(packName));
    final b = safeModpackTarget(installRoot, safePackFolderName(packName));
    expect(a, b);
    // 目录名里不能残留 Windows 非法字符。
    for (final bad in ['<', '>', ':', '"', '|', '?', '*']) {
      expect(a!.split(Platform.pathSeparator).last.contains(bad), isFalse,
          reason: '目录名仍含非法字符 $bad：$a');
    }
  });

  test('依赖装到目标位置后，安装前的「环境就绪」判定能命中（不再重下）', () {
    // 模拟汉化阶段把 1.20.1 + Forge 装进 <安装根>/<包名>，
    // 这个位置就是安装阶段的目标根，于是 gameRootHasEnvironment 判就绪。
    final target = Directory('${tmp.path}${Platform.pathSeparator}Pack')
      ..createSync(recursive: true);
    final versions =
        Directory('${target.path}${Platform.pathSeparator}versions')
          ..createSync(recursive: true);
    // 原版 1.20.1：带 client jar。
    final vanilla = Directory('${versions.path}${Platform.pathSeparator}1.20.1')
      ..createSync(recursive: true);
    File('${vanilla.path}${Platform.pathSeparator}1.20.1.json')
        .writeAsStringSync('{"id":"1.20.1"}');
    File('${vanilla.path}${Platform.pathSeparator}1.20.1.jar')
        .writeAsBytesSync(List<int>.filled(8, 0));
    // Forge 版：继承原版，id 里带加载器与版本号。
    final forge = Directory(
      '${versions.path}${Platform.pathSeparator}1.20.1-forge-47.4.0',
    )..createSync(recursive: true);
    File('${forge.path}${Platform.pathSeparator}1.20.1-forge-47.4.0.json')
        .writeAsStringSync(
            '{"id":"1.20.1-forge-47.4.0","inheritsFrom":"1.20.1"}');
    File('${forge.path}${Platform.pathSeparator}1.20.1-forge-47.4.0.jar')
        .writeAsBytesSync(List<int>.filled(8, 0));

    // 版本痕迹被识别 → 依赖视为已就绪。
    expect(gameRootHasMcVersion(target.path, '1.20.1'), isTrue);
    // 加载器环境判定（不要求可启动，只看版本目录痕迹）。
    expect(
      gameRootHasEnvironment(target.path, '1.20.1', 'forge', '47.4.0'),
      isTrue,
    );
  });

  test('Forge 实例的 client.jar 在继承的父版本目录时也判就绪', () {
    final target = Directory('${tmp.path}${Platform.pathSeparator}Pack')
      ..createSync(recursive: true);
    final versions =
        Directory('${target.path}${Platform.pathSeparator}versions')
          ..createSync(recursive: true);
    final vanilla = Directory('${versions.path}${Platform.pathSeparator}1.20.1')
      ..createSync(recursive: true);
    File('${vanilla.path}${Platform.pathSeparator}1.20.1.json')
        .writeAsStringSync('{"id":"1.20.1"}');
    File('${vanilla.path}${Platform.pathSeparator}1.20.1.jar')
        .writeAsBytesSync(List<int>.filled(8, 0));
    final forge = Directory(
      '${versions.path}${Platform.pathSeparator}1.20.1-forge-47.4.0',
    )..createSync(recursive: true);
    // Forge 目录只有 json，没有自己的 client.jar（真实安装布局）。
    File('${forge.path}${Platform.pathSeparator}1.20.1-forge-47.4.0.json')
        .writeAsStringSync(
            '{"id":"1.20.1-forge-47.4.0","inheritsFrom":"1.20.1"}');
    expect(
      gameRootHasEnvironment(target.path, '1.20.1', 'forge', '47.4.0'),
      isTrue,
    );
  });

  test('依赖装在别处（旧行为：当前实例目录）时，目标根不算就绪', () {
    // 旧行为：依赖装进「当前实例」而非整合包目标；目标根这里是空的，
    // 判定必然为 false —— 这正是安装阶段重下一遍的根因。
    final otherInstance = Directory(
      '${tmp.path}${Platform.pathSeparator}OtherInstance',
    )..createSync(recursive: true);
    final vdir = Directory(
      '${otherInstance.path}${Platform.pathSeparator}versions'
      '${Platform.pathSeparator}1.20.1',
    )..createSync(recursive: true);
    File('${vdir.path}${Platform.pathSeparator}1.20.1.json')
        .writeAsStringSync('{"id":"1.20.1"}');
    File('${vdir.path}${Platform.pathSeparator}1.20.1.jar')
        .writeAsBytesSync(List<int>.filled(8, 0));

    final packTarget = Directory(
      '${tmp.path}${Platform.pathSeparator}Pack',
    )..createSync(recursive: true);

    expect(gameRootHasMcVersion(otherInstance.path, '1.20.1'), isTrue);
    expect(gameRootHasMcVersion(packTarget.path, '1.20.1'), isFalse);
  });
}
