// 汉化资源包一键应用/移除：options.txt 启用列表、备份、幂等与中文路径。
import 'dart:io';

import 'package:mc_localizer_flutter/core/workshop_apply.dart';
import 'package:test/test.dart';

late Directory tmp;

String get sep => Platform.pathSeparator;

String _instance(String name) {
  final dir = Directory('${tmp.path}$sep$name')..createSync(recursive: true);
  return dir.path;
}

File _pack([String name = 'MC汉化启动器汉化包.zip', List<int>? bytes]) {
  final f = File('${tmp.path}$sep$name')
    ..writeAsBytesSync(bytes ?? const [1, 2, 3, 4]);
  return f;
}

void main() {
  setUp(() => tmp = Directory.systemTemp.createTempSync('workshop_apply'));
  tearDown(() {
    try {
      tmp.deleteSync(recursive: true);
    } catch (_) {}
  });

  test('应用后 zip 进入 resourcepacks，options.txt 自动启用并留备份', () {
    final inst = _instance('minecraft 中文');
    final options = File('$inst${sep}options.txt')
      ..writeAsStringSync('fullscreen:false\nresourcePacks:["vanilla"]\n');
    final pack = _pack();
    final name = pack.uri.pathSegments.last;

    final r = applyWorkshopPack(sourceZip: pack.path, instanceDir: inst);

    expect(File('$inst${sep}resourcepacks$sep$name').existsSync(), isTrue);
    expect(r.packId, 'file/$name');
    expect(r.copied, isTrue);
    expect(r.optionsUpdated, isTrue);
    expect(options.readAsStringSync(), contains('"file/$name"'));
    expect(options.readAsStringSync(), contains('fullscreen:false'));
    expect(File('${options.path}.mcworkshop.bak').existsSync(), isTrue);
    expect(isWorkshopPackApplied(inst, name), isTrue);
  });

  test('options.txt 不存在时会创建最小启用配置并指定中文语言', () {
    final inst = _instance('empty');
    final pack = _pack();
    final name = pack.uri.pathSegments.last;

    final r = applyWorkshopPack(sourceZip: pack.path, instanceDir: inst);

    expect(r.optionsUpdated, isTrue);
    final text = File('$inst${sep}options.txt').readAsStringSync();
    expect(text, contains('lang:zh_cn'));
    expect(text, contains('resourcePacks:["vanilla","file/$name"]'));
  });

  test('显式应用汉化时把英文语言项切到中文，其它语言选择保留', () {
    final enInst = _instance('english');
    final enOptions = File('$enInst${sep}options.txt')
      ..writeAsStringSync('lang:en_us\nfullscreen:false\nresourcePacks:["vanilla"]\n');
    final enPack = _pack('en-pack.zip');

    applyWorkshopPack(sourceZip: enPack.path, instanceDir: enInst);

    final enText = enOptions.readAsStringSync();
    expect(enText, contains('lang:zh_cn'));
    expect(enText, contains('fullscreen:false'));
    expect(enText, contains('"file/en-pack.zip"'));

    final jaInst = _instance('japanese');
    final jaOptions = File('$jaInst${sep}options.txt')
      ..writeAsStringSync('lang:ja_jp\nresourcePacks:["vanilla"]\n');
    final jaPack = _pack('ja-pack.zip');

    applyWorkshopPack(sourceZip: jaPack.path, instanceDir: jaInst);

    expect(jaOptions.readAsStringSync(), contains('lang:ja_jp'));
  });

  test('重复应用幂等：不重复复制也不重复写 options.txt', () {
    final inst = _instance('idem');
    final pack = _pack();
    final name = pack.uri.pathSegments.last;
    applyWorkshopPack(sourceZip: pack.path, instanceDir: inst);

    final r = applyWorkshopPack(sourceZip: pack.path, instanceDir: inst);

    expect(r.copied, isFalse);
    expect(r.optionsUpdated, isFalse);
    final text = File('$inst${sep}options.txt').readAsStringSync();
    expect(text.split('"file/$name"').length - 1, 1);
  });

  test('同名 zip 内容变化时先备份旧文件再覆盖', () {
    final inst = _instance('replace');
    final pack = _pack();
    final name = pack.uri.pathSegments.last;
    applyWorkshopPack(sourceZip: pack.path, instanceDir: inst);
    final changed = _pack(name, const [9, 9, 9, 9, 9]);

    final r = applyWorkshopPack(sourceZip: changed.path, instanceDir: inst);

    expect(r.copied, isTrue);
    expect(r.backupPath, isNotNull);
    expect(File(r.backupPath!).existsSync(), isTrue);
    expect(File('$inst${sep}resourcepacks$sep$name').readAsBytesSync(), [
      9,
      9,
      9,
      9,
      9,
    ]);
    expect(r.warnings, contains(startsWith('实例里原有的同名资源包已备份：')));
  });

  test('移除只取消启用并把 zip 移入隐藏目录，不删其他资源包', () {
    final inst = _instance('remove');
    File('$inst${sep}options.txt')
        .writeAsStringSync('resourcePacks:["vanilla","file/other.zip"]\n');
    final pack = _pack('my 汉化包.zip');
    final name = pack.uri.pathSegments.last;
    applyWorkshopPack(sourceZip: pack.path, instanceDir: inst);
    expect(File('$inst${sep}resourcepacks$sep$name').existsSync(), isTrue);

    final r = removeWorkshopPack(instanceDir: inst, packFileName: name);

    expect(r.optionsUpdated, isTrue);
    expect(r.backupPath, isNotNull);
    expect(File(r.backupPath!).existsSync(), isTrue);
    expect(File('$inst${sep}resourcepacks$sep$name').existsSync(), isFalse);
    final text = File('$inst${sep}options.txt').readAsStringSync();
    expect(text, isNot(contains('file/$name')));
    expect(text, contains('"file/other.zip"'));
    expect(isWorkshopPackApplied(inst, name), isFalse);
  });

  test('撤销移除：隐藏备份移回 resourcepacks 并重新启用', () {
    final inst = _instance('undo-remove');
    File('$inst${sep}options.txt')
        .writeAsStringSync('resourcePacks:["vanilla","file/other.zip"]\n');
    final pack = _pack('撤销包.zip');
    final name = pack.uri.pathSegments.last;
    applyWorkshopPack(sourceZip: pack.path, instanceDir: inst);
    final removed = removeWorkshopPack(instanceDir: inst, packFileName: name);
    expect(removed.backupPath, isNotNull);

    final undo = undoRemoveWorkshopPack(
      instanceDir: inst,
      packFileName: name,
      movedTo: removed.backupPath,
    );

    expect(undo.warnings, isEmpty);
    expect(File('$inst${sep}resourcepacks$sep$name').existsSync(), isTrue,
        reason: 'zip 应从隐藏备份移回原位');
    expect(File(removed.backupPath!).existsSync(), isFalse);
    expect(isWorkshopPackApplied(inst, name), isTrue, reason: '应重新启用');
    final text = File('$inst${sep}options.txt').readAsStringSync();
    expect(text, contains('"file/other.zip"'), reason: '不丢其它包');
  });

  test('resourcePacks 行格式损坏时保留原样并给出提示', () {
    final inst = _instance('broken');
    final line = 'resourcePacks:not_json\n';
    File('$inst${sep}options.txt').writeAsStringSync(line);
    final pack = _pack();

    final r = applyWorkshopPack(sourceZip: pack.path, instanceDir: inst);

    expect(r.optionsUpdated, isFalse);
    expect(
      r.warnings,
      contains(startsWith('options.txt 的 resourcePacks 行格式无法识别')),
    );
    expect(File('$inst${sep}options.txt').readAsStringSync(), line);
  });

  test('resourcePacks 行带前导空格时原地规范化，不追加第二行', () {
    final inst = _instance('leading_space');
    File('$inst${sep}options.txt')
        .writeAsStringSync('fullscreen:false\n  resourcePacks:["vanilla"]\n');
    final pack = _pack();
    final name = pack.uri.pathSegments.last;

    final r = applyWorkshopPack(sourceZip: pack.path, instanceDir: inst);

    final text = File('$inst${sep}options.txt').readAsStringSync();
    expect(r.optionsUpdated, isTrue);
    // 只有一行 resourcePacks（规范格式），没有因漏匹配追加第二行。
    expect(
      text.toLowerCase().split('resourcepacks:').length - 1,
      1,
      reason: '不应出现两条 resourcePacks 配置行',
    );
    expect(text, contains('"file/$name"'));
    expect(text, contains('fullscreen:false'));
  });

  test('resourcePacks 大小写变体被识别并写成规范格式', () {
    final inst = _instance('case_variant');
    File('$inst${sep}options.txt')
        .writeAsStringSync('ResourcePacks:["vanilla"]\n');
    final pack = _pack();
    final name = pack.uri.pathSegments.last;

    final r = applyWorkshopPack(sourceZip: pack.path, instanceDir: inst);

    final text = File('$inst${sep}options.txt').readAsStringSync();
    expect(r.optionsUpdated, isTrue);
    expect(text, contains('resourcePacks:')); // 规范大小写
    expect(text, contains('"file/$name"'));
    expect(
      text.toLowerCase().split('resourcepacks:').length - 1,
      1,
      reason: '大小写变体不应导致追加第二行',
    );
    expect(isWorkshopPackApplied(inst, name), isTrue);
  });

  test('CRLF 与 LF 混合换行不粘连，resourcePacks 行可解析', () {
    final inst = _instance('mixed_eol');
    // 第一行用 CRLF，第二行（resourcePacks）用 LF，制造混合换行。
    File('$inst${sep}options.txt').writeAsBytesSync([
      ...'fullscreen:false\r\n'.codeUnits,
      ...'resourcePacks:["vanilla"]\n'.codeUnits,
    ]);
    final pack = _pack();
    final name = pack.uri.pathSegments.last;

    final r = applyWorkshopPack(sourceZip: pack.path, instanceDir: inst);

    expect(r.optionsUpdated, isTrue);
    expect(r.warnings, isEmpty);
    final text = File('$inst${sep}options.txt').readAsStringSync();
    expect(text, contains('"file/$name"'));
    expect(text, contains('fullscreen:false'));
    expect(isWorkshopPackApplied(inst, name), isTrue);
  });

  test('不存在的源包或实例目录会抛出明确错误', () {
    final inst = _instance('guard');
    expect(
      () => applyWorkshopPack(
        sourceZip: '$tmp${sep}missing.zip',
        instanceDir: inst,
      ),
      throwsA(isA<ArgumentError>()),
    );
    final pack = _pack('exists.zip');
    expect(
      () => applyWorkshopPack(
        sourceZip: pack.path,
        instanceDir: '$tmp${sep}missing_instance',
      ),
      throwsA(isA<ArgumentError>()),
    );
  });
}
