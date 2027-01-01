// 折叠后「一行 = 一个整合包」带来的两个口径问题：
// ① 移除/删除必须按包根收拢所有版本记录；② 失效计数按可见实例聚合。
import 'dart:io';

import 'package:mc_localizer_flutter/launcher/game_scanner.dart';
import 'package:test/test.dart';

GameScanEntry entry(String root, String id, {String displayFolder = ''}) =>
    GameScanEntry(
      key: gameKey(root, id),
      root: root,
      id: id,
      displayName: id,
      displayFolder: displayFolder,
      mcVersion: '1.20.1',
      loader: 'forge',
      modsCount: 0,
      launchable: true,
    );

void main() {
  late Directory tmp;
  final sep = Platform.pathSeparator;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('pack_scope_test');
  });

  tearDown(() {
    try {
      tmp.deleteSync(recursive: true);
    } catch (_) {}
  });

  /// 造一个 1.7.7 之后的自包含整合包：`<...>/versions/<包名>/versions/<id>/<id>.json`
  String makePack(String name, List<String> ids) {
    final pack = [tmp.path, 'versions', name].join(sep);
    for (final id in ids) {
      final d = Directory([pack, 'versions', id].join(sep))
        ..createSync(recursive: true);
      File([d.path, '$id.json'].join(sep)).writeAsStringSync('{}');
    }
    return pack;
  }

  test('sameGameRoot：Windows 大小写与分隔符不敏感', () {
    expect(sameGameRoot(r'C:\Games\.minecraft', 'c:/games/.minecraft'), isTrue);
    expect(sameGameRoot(' C:/a ', 'c:/a/'), isTrue);
    expect(sameGameRoot('C:/a', 'D:/a'), isFalse);
    expect(sameGameRoot('C:/a', 'C:/a/子目录'), isFalse);
  });

  test('自包含包：同根多条记录能被收拢到一起', () {
    final pack = makePack('包A', ['1.20.1', '1.20.1-forge']);
    final a = entry(pack, '1.20.1');
    final b = entry(pack, '1.20.1-forge');
    final other = entry([tmp.path, 'games', '普通根'].join(sep), '1.20.1');
    final lib = [a, b, other];

    expect(isSelfContainedPackRoot(pack), isTrue);
    expect(isSelfContainedPackRoot(other.root), isFalse);
    expect(lib.where((x) => sameGameRoot(x.root, pack)).length, 2,
        reason: '移除/删除时应该把包内两个版本一起处理');
    expect(lib.where((x) => sameGameRoot(x.root, other.root)).length, 1);
  });

  test('包内两条都失效：只算 1 个实例，但隐藏记录数是 2', () {
    final pack = makePack('包A', ['1.20.1', '1.20.1-forge']);
    final a = entry(pack, '1.20.1');
    final b = entry(pack, '1.20.1-forge');
    final other = entry([tmp.path, 'games', '普通根'].join(sep), '1.21.1');
    final lib = [a, b, other];
    final dead = {a.key, b.key};

    expect(countAffectedInstances(lib, dead), 1,
        reason: '侧栏只显示一行，提示条不能报 2');
    expect(countDeadInsidePacks(lib, dead), 2);
    expect(countAffectedInstances(lib, {...dead, other.key}), 2,
        reason: '再加一个普通实例失效，才是 2 个');
    expect(countDeadInsidePacks(lib, {...dead, other.key}), 2);
  });

  test('只有包内代表版本正常、另一个失效：仍算 1 个实例异常', () {
    final pack = makePack('包A', ['1.20.1', '1.20.1-forge']);
    final a = entry(pack, '1.20.1', displayFolder: '包A');
    final b = entry(pack, '1.20.1-forge', displayFolder: '包A');
    final lib = [a, b];
    // 坏了的是包内没显示的那个；提示条要说清「包内 1 条折叠后看不到」。
    expect(countAffectedInstances(lib, {b.key}), 1);
    expect(countDeadInsidePacks(lib, {b.key}), 1);
    expect(collapsePackInstances(lib), hasLength(1));
  });

  test('没有失效记录时不报异常', () {
    final pack = makePack('包A', ['1.20.1-forge']);
    final lib = [entry(pack, '1.20.1-forge')];
    expect(countAffectedInstances(lib, <String>{}), 0);
    expect(countDeadInsidePacks(lib, <String>{}), 0);
  });

  test('删除折叠后的整包一行：一次就删整个包根并清掉包内全部版本记录', () {
    final pack = makePack('包A', ['1.20.1', '1.20.1-forge']);
    final a = entry(pack, '1.20.1', displayFolder: '包A');
    final b = entry(pack, '1.20.1-forge', displayFolder: '包A');
    final other = entry([tmp.path, 'games', '普通根'].join(sep), '1.20.1');
    final lib = [a, b, other];

    final scope = deleteScopeForEntry(a, lib);
    expect(scope.wholePack, isTrue);
    expect(scope.target, pack, reason: '必须删包根，不能只删 versions/<代表版本>');
    expect(scope.affected.map((e) => e.id), unorderedEquals(['1.20.1', '1.20.1-forge']));
    expect(scope.affected.any((e) => e.key == other.key), isFalse);
  });

  test('删除普通版本：只删自己的 versions/<id>，不影响同根其它版本', () {
    final root = [tmp.path, 'games', '普通根'].join(sep);
    final a = entry(root, '1.20.1');
    final b = entry(root, '1.21.1');
    final scope = deleteScopeForEntry(a, [a, b]);
    expect(scope.wholePack, isFalse);
    expect(scope.target, versionDirOf(a));
    expect(scope.affected, [a]);
  });
}
