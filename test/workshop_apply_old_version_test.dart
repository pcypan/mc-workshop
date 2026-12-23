// MC 版本分界的资源包 ID：<1.19.3 写裸名、>=1.19.3 写 file/<名>。
//
// 实机背景：1.12.2 整合包（神秘复兴）把 mcworkshop_zh 写成 file/mcworkshop_zh
// 时游戏不加载该包（任务书界面仍英文）；改成裸名 mcworkshop_zh 后立刻中文。
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:mc_localizer_flutter/core/workshop_apply.dart';
import 'package:test/test.dart';

late Directory tmp;

String get sep => Platform.pathSeparator;

File _zip(String name, Map<String, String> files) {
  final archive = Archive();
  files.forEach((path, content) {
    final bytes = utf8.encode(content);
    archive.addFile(ArchiveFile(path, bytes.length, bytes));
  });
  return File('${tmp.path}$sep$name')
    ..writeAsBytesSync(ZipEncoder().encode(archive));
}

String _packsLine(String inst) {
  final f = File('$inst${sep}options.txt');
  if (!f.existsSync()) return '';
  for (final line in f.readAsLinesSync()) {
    if (line.trimLeft().toLowerCase().startsWith('resourcepacks:')) return line;
  }
  return '';
}

({String dir, Directory dirObj}) _instance(String name) {
  final d = Directory('${tmp.path}$sep$name')..createSync(recursive: true);
  return (dir: d.path, dirObj: d);
}

void main() {
  setUp(() => tmp = Directory.systemTemp.createTempSync('workshop_ver'));
  tearDown(() {
    try {
      tmp.deleteSync(recursive: true);
    } catch (_) {}
  });

  group('版本分界判定', () {
    test('1.19.3 / 22w42a 起才是 file/ 前缀', () {
      for (final v in [
        '1.12.2',
        '1.16.5',
        '1.18.1',
        '1.19.2',
        '22w41a',
        // 加载器后缀仍按前缀的 MC 版本判定。
        '1.12.2-forge-14.23.5.2860',
      ]) {
        expect(mcVersionUsesFilePackId(v), isFalse, reason: v);
      }
      for (final v in [
        '1.19.3',
        '1.20',
        '1.20.1',
        '1.21.1',
        '22w42a',
        '23w01a',
      ]) {
        expect(mcVersionUsesFilePackId(v), isTrue, reason: v);
      }
      expect(mcVersionUsesFilePackId(''), isFalse);
    });

    test('detectInstanceMcVersion 认 .mcworkshop-pack.json 与 versions 布局', () {
      final a = _instance('pack');
      File('${a.dir}$sep.mcworkshop-pack.json').writeAsStringSync(
        '{"name":"整合包","mcVersion":"1.12.2","loader":"forge"}',
      );
      expect(detectInstanceMcVersion(a.dir), '1.12.2');

      final b = _instance('root');
      final vdir = Directory('${b.dir}${sep}versions${sep}1.20.1-forge-47.2.0')
        ..createSync(recursive: true);
      File('${vdir.path}${sep}1.20.1-forge-47.2.0.json').writeAsStringSync(
        '{"id":"1.20.1-forge-47.2.0","inheritsFrom":"1.20.1"}',
      );
      expect(detectInstanceMcVersion(b.dir), '1.20.1');

      // 版本目录布局：<dir>/<目录名>.json
      final c = _instance('1.12.2');
      File('${c.dir}${sep}1.12.2.json').writeAsStringSync('{"id":"1.12.2"}');
      expect(detectInstanceMcVersion(c.dir), '1.12.2');
    });

    test('读不到版本时按 options.txt 现有写法反推', () {
      final old = _instance('old');
      File('${old.dir}${sep}options.txt').writeAsStringSync(
        'resourcePacks:["vanilla","Sonomagy TC6 v1.6.zip"]\n',
      );
      expect(packIdForInstance(old.dir, 'mcworkshop_zh'), 'mcworkshop_zh');

      final modern = _instance('modern');
      File('${modern.dir}${sep}options.txt').writeAsStringSync(
        'resourcePacks:["vanilla","file/MandalasGUI.zip"]\n',
      );
      expect(
        packIdForInstance(modern.dir, 'mcworkshop_zh'),
        'file/mcworkshop_zh',
      );
    });
  });

  test('1.12.2 实例：文件夹形态写裸名，旧 zip 清理与识别都按裸名', () {
    final inst = _instance('mc1122');
    File('${inst.dir}$sep.mcworkshop-pack.json')
        .writeAsStringSync('{"mcVersion":"1.12.2"}');
    File('${inst.dir}${sep}options.txt')
        .writeAsStringSync('resourcePacks:["vanilla"]\n');
    final rp = Directory('${inst.dir}${sep}resourcepacks')..createSync();
    File('${rp.path}${sep}MC汉化启动器_整合包汉化包.zip')
        .writeAsBytesSync(const [1, 2, 3]);
    // 旧版 bug 留下的坏条目，应被自愈清掉。
    File('${inst.dir}${sep}options.txt').writeAsStringSync(
      'resourcePacks:["vanilla","file/mcworkshop_zh"]\n',
    );
    final pack = _zip('out.zip', {
      'pack.mcmeta': '{"pack":{"pack_format":3,"description":"汉化"}}',
      'assets/betterquesting/lang/zh_cn.lang': 'betterquesting.btn.back=返回\n',
    });

    final r = applyWorkshopPackAsFolder(
      sourceZip: pack.path,
      instanceDir: inst.dir,
    );

    expect(r.packId, 'mcworkshop_zh');
    final line = _packsLine(inst.dir);
    expect(line, contains('"mcworkshop_zh"'));
    expect(line.contains('file/mcworkshop_zh'), isFalse);
    expect(line.contains('MC汉化启动器_整合包汉化包.zip'), isFalse);
    expect(
      File('${rp.path}${sep}MC汉化启动器_整合包汉化包.zip').existsSync(),
      isFalse,
    );
    expect(isWorkshopPackApplied(inst.dir, 'mcworkshop_zh'), isTrue);
    expect(findOwnLocalizePackId(inst.dir), 'mcworkshop_zh');
  });

  test('1.12.2 实例：启动兜底启用裸名，已启用后不再改写', () {
    final inst = _instance('mc1122b');
    final dir = Directory(
      '${inst.dir}${sep}resourcepacks${sep}mcworkshop_zh',
    )..createSync(recursive: true);
    File('${dir.path}${sep}pack.mcmeta')
        .writeAsStringSync('{"pack":{"pack_format":3}}');
    File('${inst.dir}${sep}options.txt')
        .writeAsStringSync('resourcePacks:["vanilla"]\n');

    final r = ensureLocalizePackEnabled(inst.dir, mcVersion: '1.12.2');
    expect(r.changed, isTrue);
    expect(r.packName, 'mcworkshop_zh');
    expect(_packsLine(inst.dir), contains('"mcworkshop_zh"'));
    expect(_packsLine(inst.dir).contains('file/'), isFalse);

    final again = ensureLocalizePackEnabled(inst.dir, mcVersion: '1.12.2');
    expect(again.changed, isFalse);
  });

  test('1.12.2 实例：移除/撤销 zip 形态按裸名', () {
    final inst = _instance('mc1122c');
    File('${inst.dir}$sep.mcworkshop-pack.json')
        .writeAsStringSync('{"mcVersion":"1.12.2"}');
    File('${inst.dir}${sep}options.txt')
        .writeAsStringSync('resourcePacks:["vanilla"]\n');
    final pack = _zip('MC模组工坊_测试.zip', {
      'pack.mcmeta': '{"pack":{"pack_format":3}}',
    });
    final applied = applyWorkshopPack(
      sourceZip: pack.path,
      instanceDir: inst.dir,
      mcVersion: '1.12.2',
    );
    expect(applied.packId, 'MC模组工坊_测试.zip');
    expect(_packsLine(inst.dir), contains('"MC模组工坊_测试.zip"'));
    expect(isWorkshopPackApplied(inst.dir, 'MC模组工坊_测试.zip'), isTrue);

    final removed = removeWorkshopPack(
      instanceDir: inst.dir,
      packFileName: 'MC模组工坊_测试.zip',
    );
    expect(removed.packId, 'MC模组工坊_测试.zip');
    expect(_packsLine(inst.dir).contains('MC模组工坊_测试'), isFalse);

    final undo = undoRemoveWorkshopPack(
      instanceDir: inst.dir,
      packFileName: 'MC模组工坊_测试.zip',
      movedTo: removed.backupPath,
    );
    expect(undo.packId, 'MC模组工坊_测试.zip');
    expect(_packsLine(inst.dir), contains('"MC模组工坊_测试.zip"'));
    expect(
      File('${inst.dir}${sep}resourcepacks${sep}MC模组工坊_测试.zip').existsSync(),
      isTrue,
    );
  });

  test('enablePackInOptions 按版本改写输入里的 file/ 前缀', () {
    final old = _instance('packroot_old');
    final r1 = enablePackInOptions(
      old.dir,
      'file/MC汉化启动器_整合包汉化包.zip',
      mcVersion: '1.12.2',
    );
    expect(r1.changed, isTrue);
    final line1 = _packsLine(old.dir);
    expect(line1, contains('"MC汉化启动器_整合包汉化包.zip"'));
    expect(line1.contains('file/'), isFalse);

    final modern = _instance('packroot_modern');
    final r2 = enablePackInOptions(
      modern.dir,
      'MC汉化启动器_整合包汉化包.zip',
      mcVersion: '1.20.1',
    );
    expect(r2.changed, isTrue);
    expect(
      _packsLine(modern.dir),
      contains('"file/MC汉化启动器_整合包汉化包.zip"'),
    );
  });
}
