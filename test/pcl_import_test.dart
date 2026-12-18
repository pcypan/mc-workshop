/// PCL2 一键迁移探测：候选扫描、版本计数、去重、排序、整合包实例。
/// 纯 Dart，注入临时目录，不碰真实磁盘。
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/launcher/pcl_import.dart';

Directory _tmp(String tag) => Directory.systemTemp.createTempSync('pclimp_$tag');

void _makeRoot(String root, List<String> versions, {bool mods = false}) {
  Directory(root).createSync(recursive: true);
  for (final v in versions) {
    final d = Directory('$root${Platform.pathSeparator}versions${Platform.pathSeparator}$v');
    d.createSync(recursive: true);
    File('${d.path}${Platform.pathSeparator}$v.json').writeAsStringSync('{}');
  }
  if (mods) {
    Directory('$root${Platform.pathSeparator}mods').createSync(recursive: true);
  }
}

void main() {
  test('扫描注入的游戏根：数出版本、标记 mods、带上来源标签', () {
    final base = _tmp('scan');
    addTearDown(() => base.deleteSync(recursive: true));
    // APPDATA 注入为 base，模块会拼 base/.minecraft。
    final rootA = '${base.path}${Platform.pathSeparator}.minecraft';
    _makeRoot(rootA, ['1.20.1', '1.19.2', '1.18.2'], mods: true);

    // 用 env 注入 APPDATA 指向 base，drives 传空避免扫真实盘符。
    final found = discoverPclGameRoots(
      env: {'APPDATA': base.path, 'USERPROFILE': base.path},
      drives: const [],
    );
    final hit = found.where((r) => r.path == rootA).toList();
    expect(hit, isNotEmpty);
    expect(hit.first.instanceCount, 3);
    expect(hit.first.hasMods, isTrue);
    expect(hit.first.label, contains('AppData'));
  });

  test(r'读取 Setup.ini 的 LaunchFolderSelect（$ 相对路径），定位自定义层级游戏根', () {
    final base = _tmp('setup');
    addTearDown(() => base.deleteSync(recursive: true));
    // 模拟 D:\PCL2\PCL\Setup.ini + D:\PCL2\蛊真人\...\.minecraft
    final pclDir = '${base.path}${Platform.pathSeparator}PCL';
    Directory(pclDir).createSync(recursive: true);
    final custom = '${base.path}${Platform.pathSeparator}蛊真人${Platform.pathSeparator}懒人包${Platform.pathSeparator}.minecraft';
    _makeRoot(custom, ['1.21.1', '1.20.1'], mods: true);
    // $ 后是相对 PCL 父目录（base）的反斜杠路径，尾部带 \。
    final rel = '蛊真人\\懒人包\\.minecraft\\';
    File('$pclDir${Platform.pathSeparator}Setup.ini').writeAsStringSync(
      'UiHiddenOtherHelp:False\n'
      'LaunchFolderSelect:\$$rel\n'
      'LaunchVersionSelect:1.21.1\n',
    );

    final found = readPclSelectedGameRoot(
      env: {},
      drives: const [],
      pclBases: [base.path],
    );
    final hit = found.where((r) => r.path == custom).toList();
    expect(hit, isNotEmpty, reason: r'应解析 $ 相对路径到自定义游戏根');
    expect(hit.first.instanceCount, 2);
    expect(hit.first.label, 'PCL 当前使用');

    // discoverPclGameRoots 也应把它列为候选。
    final all = discoverPclGameRoots(
      env: {},
      drives: const [],
      pclBases: [base.path],
    );
    expect(all.any((r) => r.path == custom), isTrue);
  });

  test('Setup.ini 指向不存在目录时不纳入候选', () {
    final base = _tmp('setupmiss');
    addTearDown(() => base.deleteSync(recursive: true));
    final pclDir = '${base.path}${Platform.pathSeparator}PCL';
    Directory(pclDir).createSync(recursive: true);
    File('$pclDir${Platform.pathSeparator}Setup.ini').writeAsStringSync(
      'LaunchFolderSelect:\$不存在的目录\\.minecraft\\\n',
    );
    final found = readPclSelectedGameRoot(
      env: {},
      drives: const [],
      pclBases: [base.path],
    );
    expect(found, isEmpty);
  });

  test('识别 PCL2 instances 下的整合包独立实例', () {
    final base = _tmp('packs');
    addTearDown(() => base.deleteSync(recursive: true));
    final pcl2 = '${base.path}${Platform.pathSeparator}PCL2';
    final pack = '$pcl2${Platform.pathSeparator}instances${Platform.pathSeparator}MyPack${Platform.pathSeparator}.minecraft';
    _makeRoot(pack, ['1.20.1']);

    final found = discoverPclGameRoots(
      env: {},
      drives: const [],
      pclBases: [pcl2],
    );
    final hit = found.where((r) => r.path == pack).toList();
    expect(hit, isNotEmpty);
    expect(hit.first.instanceCount, 1);
    expect(hit.first.label, '整合包实例 · MyPack');
  });

  test('无 versions 又无 launcher_profiles.json 的目录不算候选', () {
    final base = _tmp('junk');
    addTearDown(() => base.deleteSync(recursive: true));
    final junk = '${base.path}${Platform.pathSeparator}PCL2${Platform.pathSeparator}.minecraft';
    Directory(junk).createSync(recursive: true);
    Directory('$junk${Platform.pathSeparator}versions').createSync(recursive: true);
    File('$junk${Platform.pathSeparator}versions${Platform.pathSeparator}1.20${Platform.pathSeparator}1.20.json')
        .createSync(recursive: true);
    // 版本目录里没有 <id>.json 本体（上面创建的是子目录里的文件，不算）。
    File('$junk${Platform.pathSeparator}versions${Platform.pathSeparator}1.20${Platform.pathSeparator}1.20.json')
        .deleteSync();
    final found = discoverPclGameRoots(env: {}, drives: const []);
    expect(found.any((r) => r.path == junk), isFalse);
  });

  test('launcher_profiles.json 存在即算候选（版本数为 0）', () {
    final base = _tmp('profile');
    addTearDown(() => base.deleteSync(recursive: true));
    final root = '${base.path}${Platform.pathSeparator}minecraft';
    Directory(root).createSync(recursive: true);
    File('$root${Platform.pathSeparator}launcher_profiles.json')
        .writeAsStringSync('{}');
    final found = discoverPclGameRoots(
      preferred: root,
      env: {},
      drives: const [],
    );
    final hit = found.where((r) => r.path == root).toList();
    expect(hit, isNotEmpty);
    expect(hit.first.instanceCount, 0);
  });

  test('结果按版本数降序（preferred 除外）', () {
    final base = _tmp('sort');
    addTearDown(() => base.deleteSync(recursive: true));
    final appdata = '${base.path}${Platform.pathSeparator}roaming';
    Directory(appdata).createSync(recursive: true);
    final root = '$appdata${Platform.pathSeparator}.minecraft';
    _makeRoot(root, ['1.20.1', '1.20', '1.19']);
    final up = '${base.path}${Platform.pathSeparator}home';
    Directory(up).createSync(recursive: true);
    final root2 = '$up${Platform.pathSeparator}.minecraft';
    _makeRoot(root2, ['1.18']);

    final found = discoverPclGameRoots(
      env: {'APPDATA': appdata, 'USERPROFILE': up},
      drives: const [],
    );
    expect(found.length, 2);
    expect(found.first.path, root, reason: '3 个版本应排在 1 个版本前');
    expect(found.last.path, root2);
  });

  test('LaunchFolderSelect 指到「<.minecraft>/versions/<包名>」真实包根时归一化回外层游戏根', () {
    // 真实自包含包根既有嵌套的 versions/<版本>/<版本>.json，也有 mods/。
    final base = _tmp('packroot');
    addTearDown(() => base.deleteSync(recursive: true));
    final pclDir = '${base.path}${Platform.pathSeparator}PCL';
    Directory(pclDir).createSync(recursive: true);
    final mc = '${base.path}${Platform.pathSeparator}.minecraft';
    _makeRoot(mc, ['1.20.1']);
    final packRoot = '$mc${Platform.pathSeparator}versions${Platform.pathSeparator}MyPack';
    final vdir = Directory(
      '$packRoot${Platform.pathSeparator}versions${Platform.pathSeparator}1.20.1-forge',
    )..createSync(recursive: true);
    File('${vdir.path}${Platform.pathSeparator}1.20.1-forge.json')
        .writeAsStringSync('{}');
    Directory('$packRoot${Platform.pathSeparator}mods').createSync(recursive: true);
    File('$pclDir${Platform.pathSeparator}Setup.ini').writeAsStringSync(
      'LaunchFolderSelect:\$.minecraft${Platform.pathSeparator}versions${Platform.pathSeparator}MyPack\n',
    );

    final found = readPclSelectedGameRoot(
      env: {},
      drives: const [],
      pclBases: [base.path],
    );
    expect(found.any((r) => r.path == packRoot), isFalse);
    expect(found.any((r) => r.path == mc), isTrue);

    final all = discoverPclGameRoots(
      env: {},
      drives: const [],
      pclBases: [base.path],
    );
    expect(all.any((r) => r.path == packRoot), isFalse);
  });
}
