// 整合包分享与增量更新：导出 / 读清单 / 差异比对 / 只装新增变更。
import 'dart:io';

import 'package:mc_localizer_flutter/core/modpack_share.dart';
import 'package:test/test.dart';

void main() {
  late Directory tmp;
  late String mcDir;
  late String modsDir;
  setUp(() {
    tmp = Directory.systemTemp.createTempSync('share_test');
    mcDir = '${tmp.path}${Platform.pathSeparator}.minecraft';
    modsDir = '$mcDir${Platform.pathSeparator}mods';
    Directory(modsDir).createSync(recursive: true);
  });
  tearDown(() {
    try {
      tmp.deleteSync(recursive: true);
    } catch (_) {}
  });

  void writeJar(String name, String content) {
    File('$modsDir${Platform.pathSeparator}$name').writeAsStringSync(content);
  }

  test('buildShareManifest 扫描 jars 并记录 sha1 / 大小', () {
    writeJar('a.jar', 'aaa');
    writeJar('b.jar.disabled', 'bbb');
    File('$modsDir${Platform.pathSeparator}readme.txt').writeAsStringSync('skip');

    final m = buildShareManifest(modsDir, name: '测试包', mcVersion: '1.20.1', loader: 'Fabric');
    expect(m.files.length, 2);
    expect(m.files.map((f) => f.path), containsAll(['a.jar', 'b.jar.disabled']));
    expect(m.files.every((f) => f.sha1.length == 40 && f.size > 0), isTrue);
    expect(m.name, '测试包');
  });

  test('导出→读取清单闭环：分享包带 mrpack 索引与 overrides', () {
    writeJar('a.jar', 'content-a');
    final out = '${tmp.path}${Platform.pathSeparator}shared.mrpack';
    final res = exportSharePack(mcDir, out, name: '我的包', mcVersion: '1.20.1', loader: 'Forge');
    expect(res.ok, isTrue, reason: res.message);
    expect(File(out).existsSync(), isTrue);

    final m = readShareManifest(out);
    expect(m, isNotNull);
    expect(m!.name, '我的包');
    expect(m.mcVersion, '1.20.1');
    expect(m.files.single.path, 'a.jar');
  });

  test('diffManifests 正确分出新增 / 移除 / 变更 / 不变', () {
    final local = ShareManifest(
      name: 'local', packVersion: '1', mcVersion: '', loader: '', createdAt: '',
      files: [
        const ModFingerprint(path: 'keep.jar', sha1: 'aa', size: 1),
        const ModFingerprint(path: 'changed.jar', sha1: 'old', size: 1),
        const ModFingerprint(path: 'gone.jar', sha1: 'cc', size: 1),
      ],
    );
    final target = ShareManifest(
      name: 'target', packVersion: '2', mcVersion: '', loader: '', createdAt: '',
      files: [
        const ModFingerprint(path: 'keep.jar', sha1: 'aa', size: 1),
        const ModFingerprint(path: 'changed.jar', sha1: 'new', size: 2),
        const ModFingerprint(path: 'added.jar', sha1: 'dd', size: 1),
      ],
    );
    final diff = diffManifests(local, target);
    expect(diff.added.single.path, 'added.jar');
    expect(diff.removed.single.path, 'gone.jar');
    expect(diff.changed.single.path, 'changed.jar');
    expect(diff.unchanged.single.path, 'keep.jar');
    expect(diff.totalChanges, 3);
  });

  test('applyShareIncrement 只装新增与变更，不动本地独有文件', () {
    // 本地：a.jar=v1, b.jar=v2
    writeJar('a.jar', 'v1');
    writeJar('b.jar', 'v2');

    // 远端分享包：a.jar=v1(不变), a.jar 升级 + 新增 c.jar
    final otherMc = '${tmp.path}${Platform.pathSeparator}other';
    final otherMods = '$otherMc${Platform.pathSeparator}mods';
    Directory(otherMods).createSync(recursive: true);
    File('$otherMods${Platform.pathSeparator}a.jar').writeAsStringSync('v1-new');
    File('$otherMods${Platform.pathSeparator}c.jar').writeAsStringSync('new-mod');
    final otherManifest = buildShareManifest(otherMods);
    final zip = '${tmp.path}${Platform.pathSeparator}incoming.mrpack';
    // 用 exportSharePack 造一个标准分享包
    final exported = exportSharePack(otherMc, zip, name: 'incoming');
    expect(exported.ok, isTrue);

    final localManifest = buildShareManifest(modsDir);
    final diff = diffManifests(localManifest, readShareManifest(zip)!);
    expect(diff.added.map((f) => f.path), contains('c.jar'));
    expect(diff.changed.map((f) => f.path), contains('a.jar'));
    expect(diff.unchanged, isEmpty); // b.jar 是本地独有，进 removed

    final applied = applyShareIncrement(zip, modsDir, diff);
    expect(applied.ok, isTrue, reason: applied.message);
    expect(applied.installed, 2);
    expect(File('$modsDir${Platform.pathSeparator}a.jar').readAsStringSync(), 'v1-new');
    expect(File('$modsDir${Platform.pathSeparator}c.jar').readAsStringSync(), 'new-mod');
    // 本地独有的 b.jar 保持不变
    expect(File('$modsDir${Platform.pathSeparator}b.jar').readAsStringSync(), 'v2');
    expect(otherManifest.files.length, 2);
  });

  test('非分享 zip 读取清单返回 null', () {
    final zip = '${tmp.path}${Platform.pathSeparator}plain.zip';
    File(zip).writeAsStringSync('not a zip');
    expect(readShareManifest(zip), isNull);
  });
}
