// 删版本库记录时的 overrides 连坐清理 / 按游戏根隔离（1.7.39）。
//
// 1.7.38 及以前 overrides 用纯 versionId 作键，两个不同游戏根下的同名版本
// （每包都有 1.20.1-forge）会共享同一份内存 / Java 设置。现在键是
// `<root>|<id>`，读不到根的老调用点仍有兼容回退。
import 'dart:io';

import 'package:mc_localizer_flutter/launcher/game_scanner.dart';
import 'package:mc_localizer_flutter/launcher/launcher_store.dart';
import 'package:test/test.dart';

GameScanEntry entry(String root, String id) => GameScanEntry(
  key: gameKey(root, id),
  root: root,
  id: id,
  displayName: id,
  mcVersion: '1.20.1',
  loader: 'forge',
  modsCount: 0,
  launchable: true,
);

void main() {
  late Directory tmp;
  final sep = Platform.pathSeparator;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('override_cleanup_test');
  });

  tearDown(() {
    try {
      tmp.deleteSync(recursive: true);
    } catch (_) {}
  });

  LauncherStore store() => LauncherStore([tmp.path, 'launcher.json'].join(sep));

  // ---------- 老口径（不带 root）：保证历史配置与老调用点不炸 ----------

  test('没有其它记录用同一 id：删记录后 override 跟着清掉', () {
    final s = store();
    final e = entry('C:/mc', '1.20.1-forge');
    s.gameLibrary.add(e);
    s.overrides[e.id] = InstanceOverride(maxMemoryMb: 8192);

    expect(s.versionIdInUse(e.id, excludingKey: e.key), isFalse);
    s.gameLibrary.removeWhere((x) => x.key == e.key);
    expect(s.dropOverrideIfUnused(e.id), isTrue);
    expect(s.overrides.containsKey(e.id), isFalse);
  });

  test('另一个根下有同名版本：override 必须留着（跨根连坐保护）', () {
    final s = store();
    final a = entry('C:/mc', '1.20.1-forge');
    final b = entry('D:/pack-a', '1.20.1-forge');
    s.gameLibrary.addAll([a, b]);
    s.overrides[a.id] = InstanceOverride(maxMemoryMb: 6144);

    // 删 a 之前查：b 还在用同一个 id。
    expect(s.versionIdInUse(a.id, excludingKey: a.key), isTrue);
    s.gameLibrary.removeWhere((x) => x.key == a.key);
    expect(s.dropOverrideIfUnused(a.id), isFalse);
    expect(s.overrides[a.id]?.maxMemoryMb, 6144,
        reason: '同名 id 仍有存活记录时不能删，否则另一个实例的内存设置会丢');
  });

  test('同名记录全删干净后，再清 override 才生效', () {
    final s = store();
    final a = entry('C:/mc', '1.20.1-forge');
    final b = entry('D:/pack-a', '1.20.1-forge');
    s.gameLibrary.addAll([a, b]);
    s.overrides[a.id] = InstanceOverride(maxMemoryMb: 6144);

    s.gameLibrary.removeWhere((x) => x.key == a.key || x.key == b.key);
    expect(s.dropOverrideIfUnused(a.id), isTrue);
    expect(s.overrides, isEmpty);
  });

  test('假 id（空串）不会误删任何东西', () {
    final s = store();
    s.overrides[''] = InstanceOverride();
    expect(s.versionIdInUse(''), isFalse);
    expect(s.dropOverrideIfUnused(''), isTrue);
    expect(s.overrides, isEmpty);
  });

  test('无主 override 启动时清掉；当前游戏根不在时整体跳过', () {
    final root = [tmp.path, 'mc'].join(sep);
    // 一个真实存在、已登记进版本库的版本。
    final live = entry(root, '1.20.1-forge-47.2.0');
    final liveDir = Directory([root, 'versions', live.id].join(sep))
      ..createSync(recursive: true);
    File([liveDir.path, '${live.id}.json'].join(sep)).writeAsStringSync('{}');
    // 一个磁盘上没有、版本库也没有的历史脏数据。
    final s = store()..minecraftDir = root;
    s.gameLibrary.add(live);
    s.overrides[live.id] = InstanceOverride(maxMemoryMb: 4096);
    s.overrides['等价无尽机械 - PeojectE Avaritia Create'] =
        InstanceOverride(maxMemoryMb: 8192);

    final dropped = s.pruneDanglingOverrides();
    expect(dropped, ['等价无尽机械 - PeojectE Avaritia Create']);
    expect(s.overrides.containsKey(live.id), isTrue, reason: '活着的不动');

    // 当前游戏根不可达（U 盘没插）：一条都不许删。
    final offline = store()..minecraftDir = [tmp.path, '没插的U盘'].join(sep);
    offline.overrides['1.20.1-forge'] = InstanceOverride();
    expect(offline.pruneDanglingOverrides(), isEmpty);
    expect(offline.overrides, hasLength(1));
  });

  // ---------- 新口径：root|id 隔离与旧数据迁移 ----------

  test('加载旧配置：纯 id 键自动迁到 root|id，设置不丢', () {
    final s = store();
    final e = entry('C:/mc', '1.20.1-forge');
    s.gameLibrary.add(e);
    s.overrides[e.id] = InstanceOverride(maxMemoryMb: 2048);
    s.save();

    final reloaded = LauncherStore.load(tmp.path);
    final k = overrideKey(e.root, e.id);
    expect(reloaded.overrides.containsKey(e.id), isFalse,
        reason: '旧键已迁走');
    expect(reloaded.overrides.containsKey(k), isTrue);
    expect(reloaded.peekOverride(e.id, root: e.root)?.maxMemoryMb, 2048);

    reloaded.gameLibrary.removeWhere((x) => x.key == e.key);
    expect(reloaded.dropOverrideIfUnused(e.id, root: e.root), isTrue);
    reloaded.save();
    final again = LauncherStore.load(tmp.path);
    expect(again.overrides, isEmpty);
    expect(again.gameLibrary, isEmpty);
  });

  test('旧配置里无主的老键不迁移，留给 prune 判定', () {
    final s = store();
    s.overrides['早就不存在的版本'] = InstanceOverride(maxMemoryMb: 2048);
    s.save();
    final reloaded = LauncherStore.load(tmp.path);
    expect(reloaded.overrides.containsKey('早就不存在的版本'), isTrue);
  });

  test('两个游戏根同名版本：内存设置互不干扰', () {
    final s = store();
    final a = entry('C:/mc', '1.20.1-forge');
    final b = entry('D:/pack', '1.20.1-forge');
    s.gameLibrary.addAll([a, b]);
    s.overrideFor(a.id, root: a.root).maxMemoryMb = 8192;
    s.overrideFor(b.id, root: b.root).maxMemoryMb = 4096;

    expect(s.overrides, hasLength(2));
    expect(s.peekOverride(a.id, root: a.root)?.maxMemoryMb, 8192);
    expect(s.peekOverride(b.id, root: b.root)?.maxMemoryMb, 4096);

    // 删 a 的记录，只清 a 的设置；b 一点不动。
    s.gameLibrary.removeWhere((x) => x.key == a.key);
    expect(s.dropOverrideIfUnused(a.id, root: a.root), isTrue);
    expect(s.peekOverride(b.id, root: b.root)?.maxMemoryMb, 4096);
  });

  test('写设置时顺手把老纯 id 键迁走，不留两份', () {
    final s = store();
    final e = entry('C:/mc', '1.20.1-forge');
    s.gameLibrary.add(e);
    s.overrides[e.id] = InstanceOverride(maxMemoryMb: 6144);

    s.overrideFor(e.id, root: e.root).maxMemoryMb = 8192;
    expect(s.overrides, hasLength(1));
    expect(s.overrides.containsKey(overrideKey(e.root, e.id)), isTrue);
    expect(s.peekOverride(e.id, root: e.root)?.maxMemoryMb, 8192,
        reason: '迁移时保留原有设置，不是新建一份空的');
  });

  test('老调用点不带 root：唯一一份设置仍读得到，多份时不猜', () {
    final s = store();
    s.overrides[overrideKey('C:/mc', '1.20.1-forge')] =
        InstanceOverride(maxMemoryMb: 8192);
    expect(s.peekOverride('1.20.1-forge')?.maxMemoryMb, 8192);

    s.overrides[overrideKey('D:/pack', '1.20.1-forge')] =
        InstanceOverride(maxMemoryMb: 4096);
    expect(s.peekOverride('1.20.1-forge'), isNull,
        reason: '两份同 id 设置时宁可回退全局，不能把 A 包的套到 B 包');
  });

  test('toSettings 按 rootDir 取对应实例的内存设置', () {
    final s = store();
    final a = entry('C:/mc', '1.20.1-forge');
    final b = entry('D:/pack', '1.20.1-forge');
    s.gameLibrary.addAll([a, b]);
    s.overrideFor(a.id, root: a.root).maxMemoryMb = 8192;
    s.overrideFor(b.id, root: b.root).maxMemoryMb = 4096;

    expect(s.toSettings(a.id, 'java.exe', rootDir: a.root).maxMemoryMb, 8192);
    expect(s.toSettings(b.id, 'java.exe', rootDir: b.root).maxMemoryMb, 4096);
  });

  test('带根的脏 override：对应根下没有版本 json 才清', () {
    final rootA = [tmp.path, '包A'].join(sep);
    final rootB = [tmp.path, '包B'].join(sep);
    // A 根下版本真实存在，B 根可达但版本已删。
    final aDir = Directory([rootA, 'versions', '1.20.1-forge'].join(sep))
      ..createSync(recursive: true);
    File([aDir.path, '1.20.1-forge.json'].join(sep)).writeAsStringSync('{}');
    Directory(rootB).createSync(recursive: true);

    final s = store()..minecraftDir = rootA;
    s.gameLibrary.add(entry(rootA, '1.20.1-forge'));
    s.overrides[overrideKey(rootA, '1.20.1-forge')] = InstanceOverride();
    s.overrides[overrideKey(rootB, '1.20.1-forge')] = InstanceOverride();

    final dropped = s.pruneDanglingOverrides();
    expect(dropped, [overrideKey(rootB, '1.20.1-forge')]);
    expect(s.overrides.containsKey(overrideKey(rootA, '1.20.1-forge')), isTrue);
  });
}
