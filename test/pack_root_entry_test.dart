import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/launcher/game_scanner.dart';

/// 在 [root] 下铺一个最小可识别版本：json + client jar + assets 索引。
void _putVersion(String root, String id, {bool withMods = false}) {
  final sep = Platform.pathSeparator;
  final dir = Directory('$root${sep}versions$sep$id')
    ..createSync(recursive: true);
  File('${dir.path}$sep$id.json').writeAsStringSync(
    '{"id":"$id","type":"release","assets":"5","assetIndex":{"id":"5"}}',
  );
  File('${dir.path}$sep$id.jar').writeAsStringSync('x');
  if (withMods) {
    Directory('${dir.path}${sep}mods').createSync();
    File('${dir.path}${sep}mods${sep}a.jar').writeAsStringSync('x');
    File('${dir.path}${sep}mods${sep}b.jar').writeAsStringSync('x');
  }
}

void _putAssets(String root) {
  final sep = Platform.pathSeparator;
  Directory('$root${sep}assets${sep}indexes').createSync(recursive: true);
  File('$root${sep}assets${sep}indexes${sep}5.json').writeAsStringSync('{}');
  Directory('$root${sep}libraries').createSync(recursive: true);
}

void main() {
  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('pack_root_entry'));
  tearDown(() {
    try {
      tmp.deleteSync(recursive: true);
    } catch (_) {}
  });

  test('自包含包根：包内原版底包与加载器版各一条（PCL 实例边界）', () {
    final sep = Platform.pathSeparator;
    final root = '${tmp.path}${sep}installed$sep我的整合包';
    _putAssets(root);
    Directory('$root${sep}mods').createSync(recursive: true);
    File('$root${sep}mods${sep}a.jar').writeAsStringSync('x');
    _putVersion(root, '1.20.1');
    _putVersion(root, '1.20.1-forge-47.2.0');

    final list = scanGameVersions(root, maxDepth: 0);
    expect(list, hasLength(2), reason: 'versions/<id> 一个目录就是一个实例');
    expect(list.map((e) => e.id).toSet(), {'1.20.1', '1.20.1-forge-47.2.0'});
    // 标题统一取包名：列表里折叠成一行后，玩家看到的应该是「包」而不是版本号。
    expect(list.map((e) => e.title).toSet(), {'我的整合包'});
    expect(list.map((e) => e.packLabel).toSet(), {'我的整合包'});
    // 折叠：原版底包 + 加载器版 → 一行，代表优先取加载器版。
    final folded = collapsePackInstances(list);
    expect(folded, hasLength(1));
    expect(folded.single.id, isNot('1.20.1'), reason: '有加载器就用加载器版当代表');
    expect(folded.single.title, '我的整合包');
  });

  test('标准 .minecraft 根：每个版本各一条，包标签为空', () {
    final sep = Platform.pathSeparator;
    final root = '${tmp.path}$sep.minecraft';
    _putAssets(root);
    _putVersion(root, '1.20.1');
    _putVersion(root, '1.20.1-forge-47.2.0');

    final list = scanGameVersions(root, maxDepth: 0);
    expect(list, hasLength(2));
    expect(list.map((e) => e.title).toSet(), {'1.20.1', '1.20.1-forge-47.2.0'});
    expect(list.every((e) => e.packLabel.isEmpty), isTrue);
  });

  test('自定义多版本目录（不在 installed、无 PCL.ini）：全部保留', () {
    final sep = Platform.pathSeparator;
    // 玩家自己改名的游戏目录：不是 .minecraft，也不是整合包根。
    final root = '${tmp.path}$sep我的游戏';
    _putAssets(root);
    _putVersion(root, '1.20.1');
    _putVersion(root, '1.18.2-forge-40.3.0');

    expect(isSelfContainedPackRoot(root), isFalse);
    final list = scanGameVersions(root, maxDepth: 0);
    expect(list, hasLength(2), reason: '目录名不叫 .minecraft 也不该被合并');
    expect(list.map((e) => e.title).toSet(), {'1.20.1', '1.18.2-forge-40.3.0'});
    // 不是包根就不该凭空冒出包标签。
    expect(list.every((e) => e.packLabel.isEmpty), isTrue);
  });

  test('带 PCL.ini 的包根：逐版本列出，标题不取包名', () {
    final sep = Platform.pathSeparator;
    final root = '${tmp.path}$sep某整合包';
    _putAssets(root);
    File('$root${sep}PCL.ini').writeAsStringSync('[Setup]');
    _putVersion(root, '1.20.1');
    _putVersion(root, '1.20.1-forge-47.2.0');

    expect(isSelfContainedPackRoot(root), isTrue);
    final list = scanGameVersions(root, maxDepth: 0);
    expect(list, hasLength(2));
    expect(
      list.map((e) => e.title).toSet(),
      {'某整合包'},
      reason: '标题一律取包名，包内版本差异留给折叠后的代表版本',
    );
    expect(list.map((e) => e.packLabel).toSet(), {'某整合包'});
    expect(collapsePackInstances(list), hasLength(1));
  });

  test('两个包都含 1.20.1：标题相同，包标签把归属分开', () {
    final sep = Platform.pathSeparator;
    for (final name in ['包A', '包B']) {
      final root = '${tmp.path}${sep}installed$sep$name';
      _putAssets(root);
      _putVersion(root, '1.20.1');
    }

    final list = scanGameVersions(tmp.path, maxDepth: 4);
    expect(list, hasLength(2));
    // 标题取包名后两行不再同名，靠包名就能分开归属。
    expect(list.map((e) => e.title).toSet(), {'包A', '包B'});
    expect(list.map((e) => e.packLabel).toSet(), {'包A', '包B'});
    expect(list.map((e) => e.key).toSet(), hasLength(2));
    expect(collapsePackInstances(list), hasLength(2), reason: '两个包各留一行');
  });

  test('包根：mods 在版本目录里 → 隔离且按版本目录计数', () {
    final sep = Platform.pathSeparator;
    final root = '${tmp.path}${sep}installed$sep沉浸战斗';
    _putAssets(root);
    Directory('$root${sep}mods').createSync(recursive: true); // 包根是空的
    _putVersion(root, 'Immersive Fight 4.1', withMods: true);

    final list = scanGameVersions(root, maxDepth: 0);
    expect(list, hasLength(1));
    expect(list.single.isolated, isTrue);
    expect(list.single.modsCount, 2, reason: '不能因为包根 mods 空就显示 0 个');
  });

  test('包根：mods 在包根 → 共享，按包根计数', () {
    final sep = Platform.pathSeparator;
    final root = '${tmp.path}${sep}installed$sep共享包';
    _putAssets(root);
    final mods = Directory('$root${sep}mods')..createSync(recursive: true);
    File('${mods.path}${sep}a.jar').writeAsStringSync('x');
    File('${mods.path}${sep}b.jar').writeAsStringSync('x');
    File('${mods.path}${sep}c.jar.disabled').writeAsStringSync('x');
    _putVersion(root, '1.21.1-NeoForge_21.1.119');

    final list = scanGameVersions(root, maxDepth: 0);
    expect(list, hasLength(1));
    expect(list.single.isolated, isFalse);
    expect(list.single.modsCount, 2);
  });

  test('包根里两个版本共用包根 mods：数字相同是真实的共享', () {
    final sep = Platform.pathSeparator;
    final root = '${tmp.path}${sep}installed$sep共用包';
    _putAssets(root);
    final mods = Directory('$root${sep}mods')..createSync(recursive: true);
    File('${mods.path}${sep}a.jar').writeAsStringSync('x');
    _putVersion(root, '26.1.1');
    _putVersion(root, 'fabric-loader-0.20.1-26.1.1');

    final list = scanGameVersions(root, maxDepth: 0);
    expect(list, hasLength(2));
    expect(list.map((e) => e.modsCount).toSet(), {1});
    expect(list.every((e) => !e.isolated), isTrue);
    // 包内两个版本都取包名：折叠后只剩一行，模组数就是共享的那 1 个。
    expect(list.map((e) => e.title).toSet(), {'共用包'});
    expect(list.map((e) => e.packLabel).toSet(), {'共用包'});
  });

  test('skipRoots：解包临时目录不算游戏', () {
    final sep = Platform.pathSeparator;
    final work = '${tmp.path}${sep}modpack_work$sep某包';
    final root = '$work$sep.minecraft';
    _putAssets(root);
    _putVersion(root, '1.20.1');

    final all = scanGameVersions(tmp.path, skipRoots: const []);
    expect(all, hasLength(1), reason: '不传 skip 时能扫到');

    final filtered = scanGameVersions(
      tmp.path,
      skipRoots: ['${tmp.path}${sep}modpack_work'],
    );
    expect(filtered, isEmpty);
  });
}
