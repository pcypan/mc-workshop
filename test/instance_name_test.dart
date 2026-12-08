/// 实例名取法对齐 PCL：名字 = 版本文件夹名，加载器/游戏版本只是标签。
///
/// 老实现把「加载器 + MC 版本」拼成名字（`forge 47.2.0 · 1.20.1`），
/// 同一套加载器装两份实例就会显示成同一行，必须锁死不许回退。
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/launcher/game_scanner.dart';
import 'package:mc_localizer_flutter/launcher/instance.dart';

void main() {
  GameScanEntry entry({
    required String id,
    String displayName = '',
    String displayFolder = '',
    String loader = 'forge',
    String mc = '1.20.1',
  }) => GameScanEntry(
    key: 'D:/mc/.minecraft|$id',
    root: 'D:/mc/.minecraft',
    id: id,
    displayName: displayName,
    displayFolder: displayFolder,
    mcVersion: mc,
    loader: loader,
    modsCount: 0,
    launchable: true,
  );

  InstanceInfo inst({
    required String id,
    String mc = '1.20.1',
    String loader = 'forge',
    String loaderVersion = '47.2.0',
  }) => InstanceInfo(
    id: id,
    dir: 'D:/mc/.minecraft/versions/$id',
    jsonPath: 'D:/mc/.minecraft/versions/$id/$id.json',
    mcVersion: mc,
    loader: loader,
    loaderVersion: loaderVersion,
    type: 'release',
    javaMajor: 17,
    hasClientJar: true,
    hasAssetIndex: true,
    missingLibraries: 0,
    totalLibraries: 0,
    modsEnabled: 0,
    modsDisabled: 0,
    sizeBytes: 0,
    lastModified: DateTime(2026),
    isolatedMods: false,
  );

  test('同一套 Forge 1.20.1 的两份实例不会重名', () {
    final a = entry(id: '1.20.1-forge-47.2.0');
    final b = entry(id: '1.20.1-forge-47.2.0 - 副本');

    expect(a.title, '1.20.1-forge-47.2.0');
    expect(b.title, '1.20.1-forge-47.2.0 - 副本');
    expect(a.title == b.title, isFalse);
  });

  test('自包含整合包：标题取包名，包内多版本靠折叠只留一行', () {
    final e = entry(
      id: '1.20.1',
      displayFolder: 'All the Mods 10 - ATM10',
    );
    // 自包含包根里每个内嵌版本都是独立实例（启动定位要 id），但玩家认的是
    // 「包」：标题取包名，包内原版底包 + 加载器版由 collapsePackInstances
    // 折叠成一行，代表优先选加载器版。
    expect(e.title, 'All the Mods 10 - ATM10');
    expect(e.packLabel, 'All the Mods 10 - ATM10');
    // 两个包依赖同一个 1.20.1：标题按包名区分，不会撞在一起。
    final other = entry(
      id: '1.20.1',
      displayFolder: '等价无尽机械 - ProjectE Avaritia Create',
    );
    expect(other.title == e.title, isFalse);
    expect(other.packLabel == e.packLabel, isFalse);
  });

  test('老配置里存的「加载器 · 版本」旧名字仍能被 id 覆盖', () {
    // 模拟升级前写进 launcher.json 的 displayName。
    final e = entry(id: '1.20.1', displayName: 'forge 47.2.0 · 1.20.1');
    expect(e.title, '1.20.1');
  });

  test('真实扫描：同加载器同 MC 的两份实例名字不同', () {
    final tmp = Directory.systemTemp.createTempSync('inst_name');
    addTearDown(() {
      try {
        tmp.deleteSync(recursive: true);
      } catch (_) {}
    });
    final root = '${tmp.path}${Platform.pathSeparator}.minecraft';
    for (final id in ['1.20.1-forge-47.2.0', '1.20.1-forge-47.2.0 - 副本']) {
      final dir = Directory(
        '$root${Platform.pathSeparator}versions'
        '${Platform.pathSeparator}$id',
      )..createSync(recursive: true);
      File(
        '${dir.path}${Platform.pathSeparator}$id.json',
      ).writeAsStringSync('{"id":"$id"}');
    }

    final list = scanInstances(root);
    expect(list, hasLength(2));
    // 名字各自等于自己的文件夹名。
    expect(list.map((e) => e.displayName).toSet(), {
      '1.20.1-forge-47.2.0',
      '1.20.1-forge-47.2.0 - 副本',
    });
  });

  test('展示目录名：标准根留空，整合包根取包名', () {
    expect(displayFolderForRoot('D:/mc/.minecraft'), '');
    expect(displayFolderForRoot('D:/mc/.minecraft/installed/ATM10'), 'ATM10');
    expect(
      displayFolderForRoot('D:/mc/installed/等价无尽机械 - ProjectE Avaritia'),
      '等价无尽机械 - ProjectE Avaritia',
    );
    // PCL 的 .minecraft 根同样留空。
    expect(
      displayFolderForRoot('D:/PCL2/蛊真人/电脑端 蛊真人 1.21.1/.minecraft'),
      '',
    );
  });

  test('InstanceInfo：名字是文件夹名，版本信息单独作标签', () {
    final a = inst(id: '1.20.1-forge-47.2.0');
    final b = inst(id: '我的整合包');

    expect(a.displayName, '1.20.1-forge-47.2.0');
    expect(b.displayName, '我的整合包');
    expect(a.displayName == b.displayName, isFalse);

    // 标签相同说明「加载器 + MC 版本」信息没丢，只是不再拿来当名字。
    expect(a.versionLabel, 'forge 47.2.0 · 1.20.1');
    expect(b.versionLabel, a.versionLabel);
    expect(
      inst(
        id: '1.21.1',
        mc: '1.21.1',
        loader: 'vanilla',
        loaderVersion: '',
      ).versionLabel,
      '原版 1.21.1',
    );
  });
}
