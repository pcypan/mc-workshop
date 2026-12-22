// 文件夹形态汉化包：解压落地、幂等覆盖、路径穿越拦截、旧 zip 清理与识别。
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:mc_localizer_flutter/core/workshop_apply.dart';
import 'package:test/test.dart';

late Directory tmp;

String get sep => Platform.pathSeparator;

String _instance([String name = 'inst']) {
  final dir = Directory('${tmp.path}$sep$name')..createSync(recursive: true);
  return dir.path;
}

/// 用 [files] 造一个 zip，返回文件。
File _zip(String name, Map<String, String> files) {
  final archive = Archive();
  files.forEach((path, content) {
    final bytes = utf8.encode(content);
    archive.addFile(ArchiveFile(path, bytes.length, bytes));
  });
  final data = ZipEncoder().encode(archive);
  return File('${tmp.path}$sep$name')..writeAsBytesSync(data);
}

String _packsLine(String inst) {
  final f = File('$inst${sep}options.txt');
  if (!f.existsSync()) return '';
  for (final line in f.readAsLinesSync()) {
    if (line.trimLeft().toLowerCase().startsWith('resourcepacks:')) return line;
  }
  return '';
}

void main() {
  setUp(() => tmp = Directory.systemTemp.createTempSync('workshop_folder'));
  tearDown(() {
    try {
      tmp.deleteSync(recursive: true);
    } catch (_) {}
  });

  test('解压成文件夹后启用 file/<目录名>，并清掉旧 zip 形态包', () {
    final inst = _instance();
    File('$inst${sep}options.txt').writeAsStringSync(
      'fullscreen:false\r\nresourcePacks:["vanilla"]\r\n',
    );
    final rp = Directory('$inst${sep}resourcepacks')..createSync();
    // 上一版 zip 形态产物：应被删除且从启用列表摘掉。
    File('${rp.path}${sep}MC模组工坊_整合包汉化包.zip')
        .writeAsBytesSync(const [1, 2, 3]);
    final pack = _zip('MC模组工坊_导出.zip', {
      'pack.mcmeta': '{"pack":{"pack_format":15,"description":"汉化"}}',
      'assets/jei/lang/zh_cn.json': '{"jei.button.subtypes":"子类型"}',
    });

    final r = applyWorkshopPackAsFolder(
      sourceZip: pack.path,
      instanceDir: inst,
    );

    final dir = Directory('${rp.path}${sep}mcworkshop_zh');
    expect(dir.existsSync(), isTrue);
    expect(File('${dir.path}${sep}pack.mcmeta').existsSync(), isTrue);
    expect(
      File('${dir.path}${sep}assets${sep}jei${sep}lang${sep}zh_cn.json')
          .readAsStringSync(),
      contains('子类型'),
    );
    expect(r.packId, 'file/mcworkshop_zh');
    final line = _packsLine(inst);
    expect(line, contains('file/mcworkshop_zh'));
    expect(line.contains('MC模组工坊_整合包汉化包.zip'), isFalse);
    expect(
      File('${rp.path}${sep}MC模组工坊_整合包汉化包.zip').existsSync(),
      isFalse,
    );
    // 换行风格保留 \r\n，其它选项不丢。
    expect(File('$inst${sep}options.txt').readAsStringSync(),
        contains('fullscreen:false'));
    expect(File('$inst${sep}options.txt').readAsStringSync(), contains('\r\n'));
  });

  test('重复应用是幂等的：条目不重复，上一版独有的旧键不残留', () {
    final inst = _instance();
    File('$inst${sep}options.txt')
        .writeAsStringSync('resourcePacks:["vanilla"]\n');
    final first = _zip('v1.zip', {
      'pack.mcmeta': '{"pack":{"pack_format":15}}',
      'assets/a/lang/zh_cn.json': '{"k":"旧"}',
    });
    applyWorkshopPackAsFolder(sourceZip: first.path, instanceDir: inst);

    final second = _zip('v2.zip', {
      'pack.mcmeta': '{"pack":{"pack_format":15}}',
      'assets/a/lang/zh_cn.json': '{"k":"新"}',
    });
    final r = applyWorkshopPackAsFolder(
      sourceZip: second.path,
      instanceDir: inst,
    );

    final dir = '$inst${sep}resourcepacks${sep}mcworkshop_zh';
    expect(
      File('$dir${sep}assets${sep}a${sep}lang${sep}zh_cn.json')
          .readAsStringSync(),
      contains('新'),
    );
    final line = _packsLine(inst);
    expect('file/mcworkshop_zh'.allMatches(line).length, 1);
    // 第二次已启用，无需再改 options.txt。
    expect(r.optionsUpdated, isFalse);
  });

  test('zip 里的路径穿越条目被跳过，不会写到实例外', () {
    final inst = _instance();
    File('$inst${sep}options.txt').writeAsStringSync('resourcePacks:[]\n');
    final evil = _zip('evil.zip', {
      'pack.mcmeta': '{"pack":{"pack_format":15}}',
      '../escaped.txt': 'should not exist',
      '/abs.txt': 'should not exist',
    });

    final r = applyWorkshopPackAsFolder(
      sourceZip: evil.path,
      instanceDir: inst,
    );

    expect(r.warnings.join('\n'), contains('可疑'));
    expect(File('${tmp.path}${sep}escaped.txt').existsSync(), isFalse);
    expect(File('$inst${sep}escaped.txt').existsSync(), isFalse);
    final dir = '$inst${sep}resourcepacks${sep}mcworkshop_zh';
    expect(File('$dir${sep}pack.mcmeta').existsSync(), isTrue);
  });

  test('第三方资源包不被清理', () {
    final inst = _instance();
    File('$inst${sep}options.txt')
        .writeAsStringSync('resourcePacks:["vanilla"]\n');
    final rp = Directory('$inst${sep}resourcepacks')..createSync();
    final third = File('${rp.path}$sep探险者指南针结构汉化 v3.3.zip')
      ..writeAsBytesSync(const [9]);
    final pack = _zip('own.zip', {
      'pack.mcmeta': '{"pack":{"pack_format":15}}',
    });

    applyWorkshopPackAsFolder(sourceZip: pack.path, instanceDir: inst);

    expect(third.existsSync(), isTrue);
    expect(_packsLine(inst).contains('探险者指南针'), isFalse);
  });

  test('空包直接报错，不留下半成品目录', () {
    final inst = _instance();
    File('$inst${sep}options.txt').writeAsStringSync('resourcePacks:[]\n');
    final empty = _zip('empty.zip', const {});

    expect(
      () => applyWorkshopPackAsFolder(sourceZip: empty.path, instanceDir: inst),
      throwsA(isA<StateError>()),
    );
    expect(
      Directory('$inst${sep}resourcepacks${sep}mcworkshop_zh').existsSync(),
      isFalse,
    );
  });

  test('打包前启用：没有 options.txt 时创建最小文件，vanilla 在首位', () {
    final root = _instance('packroot');

    final r = enablePackInOptions(root, 'MC汉化启动器_整合包汉化包.zip');

    expect(r.changed, isTrue);
    final line = _packsLine(root);
    expect(line, contains('"vanilla"'));
    expect(line, contains('file/MC汉化启动器_整合包汉化包.zip'));
    // 我们的包必须在最后 = 最高优先级。
    expect(
      line.endsWith('file/MC汉化启动器_整合包汉化包.zip"]'),
      isTrue,
      reason: line,
    );
  });

  test('打包前启用：作者已有 options.txt 时只加一行，其它设置与包序不动', () {
    final root = _instance('packroot2');
    File('$root${sep}options.txt').writeAsStringSync(
      'fullscreen:false\nlang:zh_cn\n'
      'resourcePacks:["vanilla","file/作者自带UI.zip"]\n',
    );

    final r = enablePackInOptions(root, 'file/MC汉化启动器_整合包汉化包.zip');

    expect(r.changed, isTrue);
    final text = File('$root${sep}options.txt').readAsStringSync();
    expect(text, contains('fullscreen:false'));
    expect(text, contains('lang:zh_cn'));
    final line = _packsLine(root);
    expect(line, contains('file/作者自带UI.zip'));
    expect(line, contains('file/MC汉化启动器_整合包汉化包.zip'));
  });

  test('识别优先文件夹形态，启动兜底启用它而不是旧 zip', () {
    final inst = _instance();
    File('$inst${sep}options.txt').writeAsStringSync('resourcePacks:["vanilla"]\n');
    final rp = Directory('$inst${sep}resourcepacks')..createSync();
    File('${rp.path}${sep}MC汉化启动器_整合包汉化包.zip')
        .writeAsBytesSync(const [1]);
    final dir = Directory('${rp.path}${sep}mcworkshop_zh')..createSync();
    File('${dir.path}${sep}pack.mcmeta')
        .writeAsStringSync('{"pack":{"pack_format":15}}');

    expect(findOwnLocalizePackId(inst), 'file/mcworkshop_zh');

    final r = ensureLocalizePackEnabled(inst);
    expect(r.changed, isTrue);
    expect(r.packName, 'mcworkshop_zh');
    expect(_packsLine(inst), contains('file/mcworkshop_zh'));
    expect(_packsLine(inst).contains('.zip'), isFalse);
  });
}
