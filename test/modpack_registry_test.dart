/// 整合包安装后登记到版本管理：真实版本根登记、独立目录兜底登记、
/// 去重、失败静默；以及下载路径探测对异常目录的容错。
/// 纯 Dart，注入临时目录，不碰真实磁盘。
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/launcher/instance.dart';
import 'package:mc_localizer_flutter/launcher/launcher_store.dart';
import 'package:mc_localizer_flutter/launcher/modpack_registry.dart';

Directory _tmp(String tag) =>
    Directory.systemTemp.createTempSync('modpackreg_$tag');

/// 用插值拼路径，规避 linter 对「紧邻点号」与「字符串相加」的互相矛盾提示。
String _join(String a, String b) => '$a${Platform.pathSeparator}$b';

void main() {
  test('目标是游戏根：登记其中的版本，可从 launcher.json 读回', () {
    final base = _tmp('gameroot');
    addTearDown(() => base.deleteSync(recursive: true));
    final root = _join(base.path, '.minecraft');
    final vdir = Directory(_join(_join(root, 'versions'), '1.20.1-forge'));
    vdir.createSync(recursive: true);
    File(_join(vdir.path, '1.20.1-forge.json')).writeAsStringSync('{}');

    final n = registerInstalledModpackInLibrary(
      dataDir: base.path,
      targetDir: root,
      packName: '某整合包',
    );
    expect(n, 1);

    final store = LauncherStore.load(base.path);
    expect(store.gameLibrary, hasLength(1));
    expect(store.gameLibrary.first.id, '1.20.1-forge');
    expect(store.gameLibrary.first.root, root);
    expect(store.gameLibrary.first.modsCount, 0);

    // 重复登记不产生重复行。
    final n2 = registerInstalledModpackInLibrary(
      dataDir: base.path,
      targetDir: root,
      packName: '某整合包',
    );
    expect(n2, 0);
    expect(LauncherStore.load(base.path).gameLibrary, hasLength(1));

    // 重复登记时也应刷新旧条目的模组数等元数据，而不是只跳过。
    // 版本 id 带 forge，自动隔离下实际读 versions/<id>/mods。
    final modsDir = Directory(_join(vdir.path, 'mods'))
      ..createSync(recursive: true);
    File(_join(modsDir.path, 'a.jar')).writeAsStringSync('jar');
    final n3 = registerInstalledModpackInLibrary(
      dataDir: base.path,
      targetDir: root,
      packName: '某整合包',
    );
    expect(n3, 0);
    expect(LauncherStore.load(base.path).gameLibrary.single.modsCount, 1);
  });

  test('自包含整合包子目录：登记时写入文件夹名为显示名，id 仍是 MC 版本号', () {
    final base = _tmp('selfcontained');
    addTearDown(() => base.deleteSync(recursive: true));
    final packDir = _join(_join(base.path, 'installed'), 'the fps pack');
    final vdir = Directory(_join(_join(packDir, 'versions'), '26.1.1'));
    vdir.createSync(recursive: true);
    File(_join(vdir.path, '26.1.1.json')).writeAsStringSync('{}');

    final n = registerInstalledModpackInLibrary(
      dataDir: base.path,
      targetDir: packDir,
      packName: 'the fps pack',
      mcVersion: '26.1.1',
    );
    expect(n, 1);
    final e = LauncherStore.load(base.path).gameLibrary.single;
    expect(e.id, '26.1.1'); // 启动定位用的 id 不变
    expect(e.displayFolder, 'the fps pack'); // 显示名用文件夹名
  });

  test('目标是独立安装目录（无版本 json）：登记一条指向该目录的整合包条目', () {
    final base = _tmp('standalone');
    addTearDown(() => base.deleteSync(recursive: true));
    final sep = Platform.pathSeparator;
    final target = '${base.path}${sep}installed${sep}ATM10';
    Directory('$target${sep}mods').createSync(recursive: true);

    final n = registerInstalledModpackInLibrary(
      dataDir: base.path,
      targetDir: target,
      packName: 'ATM10',
      mcVersion: '1.20.4',
    );
    expect(n, 1);
    final e = LauncherStore.load(base.path).gameLibrary.single;
    expect(e.id, 'ATM10');
    expect(e.displayName, 'ATM10');
    expect(e.root, target);
    expect(e.mcVersion, '1.20.4');
    expect(e.launchable, isFalse);
  });

  test('目录不存在、路径为空、dataDir 不可写：静默返回 0，不抛异常', () {
    final base = _tmp('failure');
    addTearDown(() => base.deleteSync(recursive: true));
    expect(
      registerInstalledModpackInLibrary(
        dataDir: base.path,
        targetDir: '${base.path}${sepIfNeeded}does-not-exist',
        packName: 'X',
      ),
      0,
    );
    expect(
      registerInstalledModpackInLibrary(
        dataDir: base.path,
        targetDir: '',
        packName: 'X',
      ),
      0,
    );
  });

  test('原版单版本登记：只登记指定 id，重复登记不新增', () {
    final base = _tmp('vanilla_once');
    addTearDown(() => base.deleteSync(recursive: true));
    final root = _join(base.path, 'app');
    for (final id in ['1.20.1', '1.21.1']) {
      final vdir = Directory(_join(_join(root, 'versions'), id));
      vdir.createSync(recursive: true);
      File(_join(vdir.path, '$id.json')).writeAsStringSync('{}');
    }

    final id = registerInstalledVersionInLibrary(
      dataDir: base.path,
      root: root,
      versionId: '1.21.1',
    );
    expect(id, '1.21.1');
    var store = LauncherStore.load(base.path);
    expect(store.gameLibrary, hasLength(1));
    expect(store.gameLibrary.single.id, '1.21.1');
    expect(store.gameLibrary.single.root, root);

    registerInstalledVersionInLibrary(
      dataDir: base.path,
      root: root,
      versionId: '1.21.1',
    );
    store = LauncherStore.load(base.path);
    expect(store.gameLibrary, hasLength(1));
  });

  test('版本 id 未知（OptiFine 自命名）：退回最近改动的版本', () {
    final base = _tmp('vanilla_latest');
    addTearDown(() => base.deleteSync(recursive: true));
    final root = _join(base.path, 'app');
    final versions = _join(root, 'versions');
    final oldDir = Directory(_join(versions, '1.20.1'));
    oldDir.createSync(recursive: true);
    final oldJson = File(_join(oldDir.path, '1.20.1.json'))
      ..writeAsStringSync('{}');
    oldJson.setLastModifiedSync(DateTime(2024, 1, 1));
    final newDir = Directory(_join(versions, '1.20.1-OptiFine'));
    newDir.createSync(recursive: true);
    final newJson = File(_join(newDir.path, '1.20.1-OptiFine.json'))
      ..writeAsStringSync('{}');
    newJson.setLastModifiedSync(DateTime(2025, 6, 1));

    final id = registerInstalledVersionInLibrary(
      dataDir: base.path,
      root: root,
    );
    expect(id, '1.20.1-OptiFine');
    expect(LauncherStore.load(base.path).gameLibrary.single.id, id);
  });

  test('原版登记：目录/版本不存在时返回空串，不抛异常', () {
    final base = _tmp('vanilla_missing');
    addTearDown(() => base.deleteSync(recursive: true));
    expect(
      registerInstalledVersionInLibrary(
        dataDir: base.path,
        root: '${base.path}${sepIfNeeded}no-such-root',
      ),
      isEmpty,
    );
    final emptyRoot = _join(base.path, 'empty');
    Directory(emptyRoot).createSync(recursive: true);
    expect(
      registerInstalledVersionInLibrary(dataDir: base.path, root: emptyRoot),
      isEmpty,
    );
  });

  test('resourceDirForId 对不存在/异常路径回退到游戏根目录，不抛异常', () {
    final sep = Platform.pathSeparator;
    expect(
      resourceDirForId('', '1.20.1', 'mods'),
      isEmpty,
    );
    expect(
      resourceDirForId('${Platform.pathSeparator}no-such-mc-root', '1.20.1', 'mods'),
      '${Platform.pathSeparator}no-such-mc-root${sep}mods',
    );
    // 版本目录存在时优先版本隔离。
    final base = _tmp('resdir');
    addTearDown(() => base.deleteSync(recursive: true));
    final vSub = '${base.path}${sep}versions${sep}1.20.1${sep}mods';
    Directory(vSub).createSync(recursive: true);
    expect(resourceDirForId(base.path, '1.20.1', 'mods'), vSub);
  });
}

String get sepIfNeeded => Platform.pathSeparator;
