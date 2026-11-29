// 「拖入 mods 文件夹」核心测试：目录展开成待汉化 jar 清单的规则。
import 'dart:io';

import 'package:mc_localizer_flutter/core/jar_collect.dart';
import 'package:test/test.dart';

void main() {
  late Directory tmp;

  String p(String rel) =>
      '${tmp.path}${Platform.pathSeparator}'
      '${rel.replaceAll('/', Platform.pathSeparator)}';

  void write(String rel) {
    final f = File(p(rel));
    f.parent.createSync(recursive: true);
    f.writeAsBytesSync(const [1, 2, 3]);
  }

  String name(String path) => path.split(Platform.pathSeparator).last;

  setUp(() => tmp = Directory.systemTemp.createTempSync('jar_collect_test'));
  tearDown(() {
    try {
      tmp.deleteSync(recursive: true);
    } catch (_) {}
  });

  /// 造一个典型的 mods 目录（含子目录、隐藏目录、汉化输出、禁用文件）。
  void makeMods() {
    write('mods/a.jar');
    write('mods/b.jar');
    write('mods/c.jar.disabled');
    write('mods/readme.txt');
    write('mods/old_zh_cn.jar');
    write('mods/sub/d.jar');
    write('mods/nested/deep/g.jar');
    write('mods/sub/.hidden/e.jar');
    write('mods/.backup/f.jar');
  }

  test('递归收集全部可汉化 jar，结果排序且不含被排除项', () async {
    makeMods();
    final r = await collectJarsFromDir(p('mods'));

    final names = r.jars.map(name).toList();
    expect(names, containsAll(['a.jar', 'b.jar', 'd.jar', 'g.jar']));
    expect(names.length, 4);
    expect(names, isNot(contains('old_zh_cn.jar')));
    expect(names, isNot(contains('c.jar.disabled')));
    expect(names, isNot(contains('readme.txt')));
    expect(names, isNot(contains('e.jar')), reason: '隐藏目录内的 jar 应跳过');
    expect(names, isNot(contains('f.jar')), reason: '.backup 内的 jar 应跳过');
    expect(r.skippedLocalized, 1);
    expect(r.skippedDisabled, 1);
    expect(r.truncated, isFalse);

    final sorted = List<String>.from(r.jars)..sort();
    expect(r.jars, equals(sorted), reason: '顺序应稳定可预期');
  });

  test('recursive=false 只扫顶层', () async {
    makeMods();
    final r = await collectJarsFromDir(p('mods'), recursive: false);

    final names = r.jars.map(name).toList();
    expect(names, containsAll(['a.jar', 'b.jar']));
    expect(names, isNot(contains('d.jar')));
    expect(names, isNot(contains('g.jar')));
  });

  test('忽略 PCL 的 .jar.disabled 与非 jar 文件', () async {
    write('mods/only.jar.disabled');
    write('mods/note.txt');
    write('mods/archive.zip');
    write('mods/real.jar');
    final r = await collectJarsFromDir(p('mods'));

    expect(r.jars.map(name), ['real.jar']);
    expect(r.skippedDisabled, 1);
  });

  test('文件夹里只剩已禁用 mod 与汉化输出时返回空清单并计数', () async {
    write('mods/a.jar.disabled');
    write('mods/a_zh_cn.jar');
    final r = await collectJarsFromDir(p('mods'));

    expect(r.isEmpty, isTrue);
    expect(r.skippedDisabled, 1);
    expect(r.skippedLocalized, 1);
  });

  test('序号备份 .jar.disabled.N 也计入已禁用、不混进待汉化清单', () async {
    write('mods/a.jar');
    write('mods/a.jar.disabled');
    write('mods/a.jar.disabled.1');
    write('mods/b.jar.disabled.2');
    final r = await collectJarsFromDir(p('mods'));

    expect(r.jars.map(name), ['a.jar'], reason: '序号备份不能被当成普通 jar');
    expect(r.skippedDisabled, 3);
  });

  test('跳过多个汉化输出并计数', () async {
    write('mods/a.jar');
    write('mods/a_zh_cn.jar');
    write('mods/b.jar');
    write('mods/b_zh_cn.jar');
    final r = await collectJarsFromDir(p('mods'));

    expect(r.jars.map(name), ['a.jar', 'b.jar']);
    expect(r.skippedLocalized, 2);
  });

  test('相对路径调用时不会把条目误判为隐藏目录', () async {
    makeMods();
    final cwd = Directory.current.path;
    Directory.current = tmp.path;
    try {
      final r = await collectJarsFromDir('mods');
      expect(r.jars.length, 4);
      expect(r.skippedLocalized, 1);
    } finally {
      Directory.current = cwd;
    }
  });

  test('目录不存在时返回空且不抛异常', () async {
    final r = await collectJarsFromDir(p('missing_dir'));
    expect(r.isEmpty, isTrue);
    expect(r.jars, isEmpty);
    expect(r.scanned, 0);
  });

  test('空目录返回空清单', () async {
    Directory(p('mods')).createSync(recursive: true);
    final r = await collectJarsFromDir(p('mods'));
    expect(r.isEmpty, isTrue);
  });

  test('超过条目上限时提前停止并标记 truncated', () async {
    makeMods();
    final r = await collectJarsFromDir(p('mods'), maxEntries: 2);
    expect(r.truncated, isTrue);
    expect(r.scanned, greaterThan(2));
  });

  test('PCL/HMCL 完整包：.minecraft 下的版本隔离 mods 可收集', () async {
    write('.minecraft/versions/Immersive Fight 4.1/mods/a.jar');
    write('.minecraft/versions/Immersive Fight 4.1/mods/b.jar');
    write('.minecraft/mods/root.jar');
    write('.minecraft/libraries/lib.jar');
    write('.git/hooks/x.jar');
    final r = await collectJarsFromDir(tmp.path);

    final names = r.jars.map(name).toList();
    expect(names, containsAll(['a.jar', 'b.jar', 'root.jar', 'lib.jar']));
    expect(names, isNot(contains('x.jar')), reason: '.git 仍应跳过');
  });
}
