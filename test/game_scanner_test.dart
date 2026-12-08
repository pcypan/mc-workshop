/// 磁盘游戏扫描：递归找 .minecraft、扁平列版本、去重、深度限制、序列化。
/// 纯 Dart，注入临时目录，不碰真实磁盘。
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/launcher/game_scanner.dart';

Directory _tmp(String tag) =>
    Directory.systemTemp.createTempSync('gamescan_$tag');

/// 造一个带若干版本的 .minecraft 根。
String _makeRoot(String base, String name, List<String> versions) {
  final root = '$base${Platform.pathSeparator}$name';
  Directory(root).createSync(recursive: true);
  for (final v in versions) {
    final d = Directory(
      '$root${Platform.pathSeparator}versions${Platform.pathSeparator}$v',
    );
    d.createSync(recursive: true);
    File('${d.path}${Platform.pathSeparator}$v.json').writeAsStringSync('{}');
  }
  return root;
}

/// 造一个 1.7.7 布局的自包含整合包包根：`.minecraft/versions/<包名>/versions/<id>/<id>.json`。
String _makePack(String gameRoot, String packName, String id) {
  final sep = Platform.pathSeparator;
  final pack = Directory('$gameRoot${sep}versions$sep$packName')
    ..createSync(recursive: true);
  final v = Directory('${pack.path}${sep}versions$sep$id')
    ..createSync(recursive: true);
  File('${v.path}$sep$id.json').writeAsStringSync('{}');
  return pack.path;
}

void main() {
  test('1.7.7 布局：整合包根嵌在 .minecraft/versions 下也能扫到', () {
    final base = _tmp('nestedpack');
    addTearDown(() => base.deleteSync(recursive: true));
    // 有原版版本时 findGameRoots 命中 .minecraft 就停止下钻，
    // 包根必须靠补扫那一层才能被发现。
    final mc = _makeRoot(base.path, '.minecraft', ['1.21.1']);
    final pack = _makePack(mc, '我的整合包', '1.20.1');

    final roots = findGameRoots(base.path, skipDirNames: const {});
    expect(roots, contains(mc));
    expect(roots, contains(pack));

    final found = scanGameVersions(base.path, skipDirNames: const {});
    expect(found.length, 2);
    final entry = found.firstWhere((e) => e.root == pack);
    expect(entry.id, '1.20.1');
    expect(entry.displayFolder, '我的整合包');
  });

  test('普通版本目录不会被误判成内嵌整合包包根', () {
    final base = _tmp('plainver');
    addTearDown(() => base.deleteSync(recursive: true));
    final mc = _makeRoot(base.path, '.minecraft', ['1.21.1']);
    final plain = '$mc${Platform.pathSeparator}versions'
        '${Platform.pathSeparator}1.20.1-forge';
    Directory(plain).createSync(recursive: true);
    File('$plain${Platform.pathSeparator}1.20.1-forge.json')
        .writeAsStringSync('{}');

    expect(isSelfContainedPackRoot(plain), isFalse);
    final found = scanGameVersions(base.path, skipDirNames: const {});
    expect(found.map((e) => e.id), contains('1.20.1-forge'));
    expect(found.firstWhere((e) => e.id == '1.20.1-forge').displayFolder, isEmpty);
  });

  test('递归扫描所选文件夹：找出嵌套两层的游戏根与全部版本', () {
    final base = _tmp('nested');
    addTearDown(() => base.deleteSync(recursive: true));
    // 游戏根藏在 所选文件夹/游戏/整合包A/.minecraft 两层深处。
    _makeRoot(
      '${base.path}${Platform.pathSeparator}游戏${Platform.pathSeparator}整合包A',
      '.minecraft',
      ['1.20.1', '1.19.2'],
    );

    final found = scanGameVersions(base.path, skipDirNames: const {});
    expect(found.length, 2);
    expect(found.map((e) => e.id).toList()..sort(), ['1.19.2', '1.20.1']);
    expect(found.every((e) => e.root.endsWith('.minecraft')), isTrue);
    expect(found.every((e) => e.key.contains('|')), isTrue);
  });

  test('多个游戏根 + 同 id 去重：key 按 root|id 区分', () {
    final base = _tmp('multi');
    addTearDown(() => base.deleteSync(recursive: true));
    final r1 = _makeRoot(base.path, 'rootA', ['1.20.1']);
    final r2 = _makeRoot(base.path, 'rootB', ['1.20.1']);

    final found = scanGameVersions(base.path, skipDirNames: const {});
    expect(found.length, 2); // 同版本 id 但不同根，算两条。
    expect(found.map((e) => e.key).toSet().length, 2);
    expect(found.any((e) => e.root == r1), isTrue);
    expect(found.any((e) => e.root == r2), isTrue);
  });

  test('重复扫描同一路径不会产生重复条目', () {
    final base = _tmp('dedupe');
    addTearDown(() => base.deleteSync(recursive: true));
    _makeRoot(base.path, 'r', ['1.20.1', '1.18.2']);

    final a = scanGameVersions(base.path, skipDirNames: const {});
    final b = scanGameVersions(base.path, skipDirNames: const {});
    expect(a.map((e) => e.key).toSet().length, 2);
    expect(a.map((e) => e.key).toSet(), b.map((e) => e.key).toSet());
  });

  test('maxDepth 限制递归深度：超深的游戏根扫不到', () {
    final base = _tmp('depth');
    addTearDown(() => base.deleteSync(recursive: true));
    // 深 3 层：base/a/b/c/.minecraft
    final deep =
        '${base.path}${Platform.pathSeparator}a${Platform.pathSeparator}b${Platform.pathSeparator}c';
    _makeRoot(deep, '.minecraft', ['1.20.1']);

    expect(
      scanGameVersions(base.path, maxDepth: 1, skipDirNames: const {}),
      isEmpty,
    );
    expect(
      scanGameVersions(base.path, maxDepth: 4, skipDirNames: const {}),
      isNotEmpty,
    );
  });

  test('跳过目录名生效：被跳过的分支不扫描', () {
    final base = _tmp('skip');
    addTearDown(() => base.deleteSync(recursive: true));
    _makeRoot(
      '${base.path}${Platform.pathSeparator}node_modules',
      '.minecraft',
      ['1.20.1'],
    );
    _makeRoot('${base.path}${Platform.pathSeparator}我的游戏', '.minecraft', [
      '1.19.2',
    ]);

    final found = scanGameVersions(
      base.path,
      skipDirNames: const {'node_modules'},
    );
    expect(found.length, 1);
    expect(found.first.id, '1.19.2');
  });

  test('空路径 / 不存在的路径返回空列表', () {
    expect(scanGameVersions(''), isEmpty);
    expect(
      scanGameVersions('Z:${Platform.pathSeparator}__not_exist__'),
      isEmpty,
    );
  });

  test('GameScanEntry 序列化往返一致', () {
    const e = GameScanEntry(
      key: 'd:/mc/.minecraft|1.20.1',
      root: 'D:/mc/.minecraft',
      id: '1.20.1',
      displayName: '原版 1.20.1',
      mcVersion: '1.20.1',
      loader: 'vanilla',
      modsCount: 12,
      launchable: true,
    );
    final json = e.toJson();
    final back = GameScanEntry.fromJson(json);
    expect(back.key, e.key);
    expect(back.root, e.root);
    expect(back.id, e.id);
    expect(back.displayName, e.displayName);
    expect(back.modsCount, 12);
    expect(back.launchable, isTrue);
    expect(back.isStar, isFalse);
  });

  test('收藏标记序列化往返一致', () {
    const e = GameScanEntry(
      key: 'k',
      root: 'r',
      id: '1.20.1',
      displayName: 'n',
      mcVersion: '1.20.1',
      loader: 'forge',
      modsCount: 0,
      launchable: true,
      isStar: true,
    );
    expect(GameScanEntry.fromJson(e.toJson()).isStar, isTrue);
    // 老配置缺 isStar 键默认 false。
    final json = e.toJson()..remove('isStar');
    expect(GameScanEntry.fromJson(json).isStar, isFalse);
    // copyWith 只改收藏，其它字段不变。
    final flipped = e.copyWith(isStar: false);
    expect(flipped.isStar, isFalse);
    expect(flipped.loader, 'forge');
    expect(flipped.key, 'k');
  });

  test('目录指纹：无变化时稳定，增版本后改变', () {
    final tmp = Directory.systemTemp.createTempSync('scan_fp');
    addTearDown(() {
      try {
        tmp.deleteSync(recursive: true);
      } catch (_) {}
    });
    final versions = Directory('${tmp.path}${Platform.pathSeparator}versions')
      ..createSync();
    for (final id in ['1.20.1', '1.19.2']) {
      final d = Directory('${versions.path}${Platform.pathSeparator}$id')
        ..createSync();
      File('${d.path}${Platform.pathSeparator}$id.json').writeAsStringSync('{}');
    }
    final fp1 = gameScanSignature(tmp.path, skipDirNames: const {});
    expect(fp1, isNotEmpty);
    expect(gameScanSignature(tmp.path, skipDirNames: const {}), fp1);

    final added = Directory('${versions.path}${Platform.pathSeparator}1.18.1')
      ..createSync();
    File('${added.path}${Platform.pathSeparator}1.18.1.json')
        .writeAsStringSync('{}');
    final fp2 = gameScanSignature(tmp.path, skipDirNames: const {});
    expect(fp2, isNot(fp1));
    expect(gameScanSignature('Z:${Platform.pathSeparator}__not_exist__',
        skipDirNames: const {}), isEmpty);
  });

  // 回归：顶层 isolate 包装函数必须在 Flutter binding 存在时能返回结果。
  // 若把 Isolate.run 闭包内联进 State 方法，会捕获 this 里的
  // WidgetsFlutterBinding（unsendable），真实应用表现为"扫描失败/报警"。
  test('isolate 包装函数：扫描与指纹在 Flutter binding 下不抛 unsendable', () async {
    final base = _tmp('iso');
    addTearDown(() {
      try {
        base.deleteSync(recursive: true);
      } catch (_) {}
    });
    final root = _makeRoot(base.path, '.minecraft', ['1.20.1']);

    final found = await scanGameVersionsInIsolate(base.path);
    expect(found.length, 1);
    expect(found.first.id, '1.20.1');
    expect(found.first.root, root);

    final sig = await gameScanSignatureInIsolate(base.path);
    expect(sig, isNotEmpty);
  });

  test('隐藏标记序列化：老配置默认 false，copyWith 只改这一项', () {
    const e = GameScanEntry(
      key: 'k',
      root: 'r',
      id: '1.20.1',
      displayName: 'n',
      mcVersion: '1.20.1',
      loader: 'forge',
      modsCount: 0,
      launchable: true,
      hidden: true,
    );
    final json = e.toJson();
    expect(GameScanEntry.fromJson(json).hidden, isTrue);
    expect(GameScanEntry.fromJson(json..remove('hidden')).hidden, isFalse);
    expect(e.copyWith(hidden: false).hidden, isFalse);
    expect(e.copyWith(hidden: false).loader, 'forge');
  });

  test('扫描识别 .pclignore：隐藏版本带 hidden 标记', () {
    final base = _tmp('ignore');
    addTearDown(() => base.deleteSync(recursive: true));
    final root = _makeRoot(base.path, '.minecraft', ['1.20.1', '1.19.2']);
    File(
      '$root${Platform.pathSeparator}versions${Platform.pathSeparator}'
      '1.19.2${Platform.pathSeparator}.pclignore',
    ).writeAsStringSync('');

    final found = scanGameVersions(base.path, skipDirNames: const {});
    expect(found.length, 2);
    expect(found.singleWhere((e) => e.id == '1.19.2').hidden, isTrue);
    expect(found.singleWhere((e) => e.id == '1.20.1').hidden, isFalse);
  });

  test('版本分组：隐藏 > 错误 > 收藏 > 加载器 > 原版 > 快照 > 愚人节', () {
    GameScanEntry e(String id, String mc, String loader,
            {bool star = false, bool ok = true, bool hidden = false}) =>
        GameScanEntry(
          key: id,
          root: 'r',
          id: id,
          displayName: id,
          mcVersion: mc,
          loader: loader,
          modsCount: 0,
          launchable: ok,
          isStar: star,
          hidden: hidden,
        );

    expect(categoryOf(e('a', '1.20.1', 'forge', hidden: true)),
        VersionCategory.hidden);
    expect(categoryOf(e('a', '1.20.1', 'forge', ok: false)),
        VersionCategory.error);
    expect(categoryOf(e('a', '1.20.1', 'forge', star: true)),
        VersionCategory.star);
    expect(categoryOf(e('a', '1.20.1', 'forge')), VersionCategory.api);
    expect(categoryOf(e('a', '1.20.1', 'vanilla')), VersionCategory.vanilla);
    expect(categoryOf(e('a', '23w14a', 'vanilla')), VersionCategory.snapshot);
    expect(categoryOf(e('20w14infinite', '20w14infinite', 'vanilla')),
        VersionCategory.fool);
  });

  test('版本列表按分组排序，组内新版本在前', () {
    GameScanEntry e(String id, String mc, String loader,
            {bool star = false}) =>
        GameScanEntry(
          key: id,
          root: 'r',
          id: id,
          displayName: id,
          mcVersion: mc,
          loader: loader,
          modsCount: 0,
          launchable: true,
          isStar: star,
        );

    final sorted = sortGameLibrary([
      e('old', '1.18.2', 'vanilla'),
      e('mod', '1.20.1', 'forge'),
      e('new', '1.21.1', 'vanilla'),
      e('fav', '1.19.2', 'vanilla', star: true),
    ]);
    expect(sorted.map((x) => x.id).toList(), ['fav', 'mod', 'new', 'old']);
  });

  group('groupLibraryRows', () {
    GameScanEntry entry(String id, {String pack = ''}) => GameScanEntry(
      key: 'r|$id',
      root: 'r',
      id: id,
      displayName: id,
      displayFolder: pack,
      mcVersion: id,
      loader: '',
      modsCount: 0,
      launchable: true,
    );

    test('同一整合包的版本收在一条分组标题下，且默认就全部展开', () {
      final rows = groupLibraryRows([
        entry('1.20.1'),
        entry('26.3'),
        entry('Immersive Fight 4.1', pack: '沉浸战斗'),
        entry('1.20.1-forge', pack: '沉浸战斗'),
      ]);
      // 2 个普通版本 + 1 条分组标题 + 2 个包内版本。
      expect(rows.length, 5);
      expect(rows[0], isA<EntryRow>());
      expect(rows[1], isA<EntryRow>());
      final g = rows[2];
      expect(g, isA<PackGroupRow>());
      expect((g as PackGroupRow).pack, '沉浸战斗');
      expect(g.count, 2);
      expect((rows[3] as EntryRow).entry.id, 'Immersive Fight 4.1');
      expect((rows[4] as EntryRow).entry.id, '1.20.1-forge');
      // 不再折叠：可见行与完整行序列一致。
      expect(visibleLibraryRows(rows).length, rows.length);
    });

    test('没有整合包标签时原样输出，顺序不变', () {
      final rows = groupLibraryRows([entry('a'), entry('b')]);
      expect(rows.every((r) => r is EntryRow), isTrue);
      expect(rows.map((r) => (r as EntryRow).entry.id).toList(), ['a', 'b']);
    });

    test('多版本整合包不再折叠：标题与包内版本一起出现', () {
      final rows = groupLibraryRows([
        entry('26.3'),
        entry('Immersive Fight 4.1', pack: '沉浸战斗'),
        entry('1.20.1-forge', pack: '沉浸战斗'),
      ]);
      final shown = visibleLibraryRows(rows);
      expect(shown.length, 4);
      expect((shown[0] as EntryRow).entry.id, '26.3');
      expect(shown[1], isA<PackGroupRow>());
      expect((shown[1] as PackGroupRow).count, 2);
      expect((shown[2] as EntryRow).entry.id, 'Immersive Fight 4.1');
      expect((shown[3] as EntryRow).entry.id, '1.20.1-forge');
    });

    test('单版本整合包不套标题，直接就是那一条', () {
      final rows = groupLibraryRows([entry('1.21.1-NeoForge_21.1.119', pack: '蛊真人')]);
      final shown = visibleLibraryRows(rows);
      expect(shown.length, 1);
      expect(shown.single, isA<EntryRow>());
      expect((shown.single as EntryRow).entry.id, '1.21.1-NeoForge_21.1.119');
    });
  });

  group('preferLoaderVersions', () {
    GameScanEntry e(String id, String loader, {String pack = ''}) => GameScanEntry(
      key: 'r|$id',
      root: 'r',
      id: id,
      displayName: id,
      displayFolder: pack,
      mcVersion: '1.20.1',
      loader: loader,
      modsCount: 0,
      launchable: true,
    );

    test('包里有加载器版时隐藏原版底包', () {
      final out = preferLoaderVersions([
        e('1.20.1', 'vanilla', pack: 'DeceasedCraft'),
        e('1.20.1-forge-47.4.0', 'Forge', pack: 'DeceasedCraft'),
      ]);
      expect(out.map((x) => x.id).toList(), ['1.20.1-forge-47.4.0']);
    });

    test('包里只有原版时照常显示原版', () {
      final out = preferLoaderVersions([
        e('1.20.1', 'vanilla', pack: '某原版包'),
      ]);
      expect(out.map((x) => x.id).toList(), ['1.20.1']);
    });

    test('包外的独立原版版本不受影响', () {
      final out = preferLoaderVersions([
        e('1.21.1', 'vanilla'),
        e('1.20.1-forge', 'Forge', pack: 'P'),
      ]);
      expect(out.map((x) => x.id).toList(), ['1.21.1', '1.20.1-forge']);
    });

    test('原版判定：空值与 vanilla 等价，unknown 保留', () {
      expect(isVanillaLoaderName(''), isTrue);
      expect(isVanillaLoaderName('Vanilla'), isTrue);
      expect(isVanillaLoaderName('Forge'), isFalse);
      final out = preferLoaderVersions([
        e('bad', 'unknown', pack: 'P'),
        e('1.20.1-forge', 'Forge', pack: 'P'),
      ]);
      expect(out.map((x) => x.id).toList(), ['bad', '1.20.1-forge']);
    });
  });

  group('collapsePackInstances（一个整合包只显示一行）', () {
    // root 指向一个临时包根，displayFolder 作为 packLabel；用真目录才能
    // 测到 packDisplayNameForRoot 读清单 name 的行为。
    late Directory base;

    setUp(() {
      base = _tmp('collapse');
    });

    GameScanEntry packEntry(
      String id, {
      required String root,
      required String pack,
      String loader = 'vanilla',
      bool launchable = true,
      int mods = 0,
      bool hidden = false,
    }) =>
        GameScanEntry(
          key: '$root|$id',
          root: root,
          id: id,
          displayName: id,
          displayFolder: pack,
          mcVersion: '1.20.1',
          loader: loader,
          modsCount: mods,
          launchable: launchable,
          hidden: hidden,
        );

    test('同包多版本折叠成一行，有加载器的优先', () {
      final root = base.path;
      final out = collapsePackInstances([
        packEntry('1.20.1', root: root, pack: 'P'),
        packEntry('1.20.1-forge', root: root, pack: 'P', loader: 'Forge'),
      ]);
      expect(out.length, 1);
      expect(out.first.id, '1.20.1-forge');
    });

    test('全是原版时取可启动 / 模组多的那个', () {
      final root = base.path;
      final out = collapsePackInstances([
        packEntry('broken', root: root, pack: 'P', launchable: false, mods: 10),
        packEntry('good', root: root, pack: 'P', launchable: true, mods: 2),
      ]);
      expect(out.length, 1);
      expect(out.first.id, 'good');
    });

    test('隐藏项不当代表，除非包里只有它', () {
      final root = base.path;
      final out = collapsePackInstances([
        packEntry('hidden', root: root, pack: 'P', hidden: true, loader: 'Forge'),
        packEntry('shown', root: root, pack: 'P', loader: 'vanilla'),
      ]);
      expect(out.first.id, 'shown');
      final only = collapsePackInstances([
        packEntry('hidden', root: root, pack: 'P', hidden: true),
      ]);
      expect(only.first.id, 'hidden');
    });

    test('标题按整合清单 name 显示，不是内部 id', () {
      final root = base.path;
      File('$root${Platform.pathSeparator}.mcworkshop-pack.json')
          .writeAsStringSync('{"name":"我的整合包","mcVersion":"1.20.1"}');
      final out = collapsePackInstances([
        packEntry('1.20.1', root: root, pack: '文件夹名'),
        packEntry('1.20.1-forge', root: root, pack: '文件夹名', loader: 'Forge'),
      ]);
      expect(out.length, 1);
      expect(out.first.title, '我的整合包');
    });

    test('包外独立版本原样保留，不与包内条目合并', () {
      final root = base.path;
      final out = collapsePackInstances([
        packEntry('1.21.1', root: 'r2', pack: ''),
        packEntry('1.20.1', root: root, pack: 'P'),
        packEntry('1.20.1-forge', root: root, pack: 'P', loader: 'Forge'),
        packEntry('1.19.2', root: 'r3', pack: ''),
      ]);
      expect(out.map((x) => x.id).toList(), ['1.21.1', '1.19.2', '1.20.1-forge']);
    });
  });
}
