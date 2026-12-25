import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:mc_localizer_flutter/core/modpack.dart';
import 'package:mc_localizer_flutter/core/modpack_hardcoded.dart';
import 'package:test/test.dart';

const String _sep = '';
Future<(Map<String, String>, List<String>)> _fakeBackend(
  Map<String, String> flat,
) async =>
    (flat.map((k, v) => MapEntry(k, '译_$v')), const <String>[]);

/// 造一个带 mods.toml 描述 + 内置资源包简介 + 语言文件的 jar。
File _makeJar(Directory dir, String name) {
  final a = Archive()
    ..addFile(ArchiveFile.string(
      'META-INF/neoforge.mods.toml',
      'modLoader="javafml"\nlicense="MIT"\n[[mods]]\nmodId="demo"\n'
          'description="Adds various food related HUD improvements"\n',
    ))
    ..addFile(ArchiveFile.string(
      'assets/demo/pack.mcmeta',
      '{"pack":{"pack_format":15,"description":"Resources for JourneyMap"}}',
    ))
    ..addFile(ArchiveFile.string(
      'assets/demo/lang/en_us.json',
      jsonEncode({'item.demo.stone': 'Stone'}),
    ));
  final f = File('${dir.path}${Platform.pathSeparator}$name')
    ..parent.createSync(recursive: true)
    ..writeAsBytesSync(ZipEncoder().encode(a));
  return f;
}

String _entry(File jar, String name) {
  final arc = ZipDecoder().decodeBytes(jar.readAsBytesSync());
  final f = arc.files.firstWhere((e) => e.name == name);
  return utf8.decode(f.content as List<int>);
}

void main() {
  late Directory tmp;

  setUp(() => tmp = Directory.systemTemp.createTempSync('mcw_hardcoded_'));
  tearDown(() {
    try {
      tmp.deleteSync(recursive: true);
    } catch (_) {}
  });

  test('把 mods.toml 描述与内置资源包简介译成中文，语言文件不动', () async {
    final mods = Directory('${tmp.path}${Platform.pathSeparator}mods')
      ..createSync();
    final jar = _makeJar(mods, 'demo.jar');

    final r = await applyModpackHardcodedTexts(
      modsDir: mods.path,
      backend: _fakeBackend,
    );

    expect(r.jars, 1);
    expect(r.translated, greaterThanOrEqualTo(2), reason: r.warnings.join('; '));
    expect(r.label, contains('模组元数据'));

    expect(_entry(jar, 'META-INF/neoforge.mods.toml'),
        contains('译_Adds various food related HUD improvements'));
    expect(_entry(jar, 'assets/demo/pack.mcmeta'),
        contains('译_Resources for JourneyMap'));
    // 语言文件由资源包负责，硬编码管线绝不碰。
    expect(_entry(jar, 'assets/demo/lang/en_us.json'), contains('"Stone"'));
  });

  test('写回前强制备份原版为 xxx.jar.disabled，且备份内容未被改', () async {
    final mods = Directory('${tmp.path}${Platform.pathSeparator}mods')
      ..createSync();
    final jar = _makeJar(mods, 'demo.jar');
    final before = jar.readAsBytesSync();

    await applyModpackHardcodedTexts(modsDir: mods.path, backend: _fakeBackend);

    final bak = File('${jar.path}.disabled');
    expect(bak.existsSync(), isTrue);
    expect(bak.readAsBytesSync(), before);
  });

  test('重复运行是幂等的：英文已被替换掉，第二次不再命中', () async {
    final mods = Directory('${tmp.path}${Platform.pathSeparator}mods')
      ..createSync();
    _makeJar(mods, 'demo.jar');

    final first = await applyModpackHardcodedTexts(
        modsDir: mods.path, backend: _fakeBackend);
    expect(first.translated, greaterThan(0));

    final second = await applyModpackHardcodedTexts(
        modsDir: mods.path, backend: _fakeBackend);
    expect(second.translated, 0, reason: second.warnings.join('; '));
  });

  test('多个 jar 合并成一次后端调用（不再逐 jar 串行请求），且全部写回', () async {
    final mods = Directory('${tmp.path}${Platform.pathSeparator}mods')
      ..createSync();
    final a = _makeJar(mods, 'a.jar');
    final b = _makeJar(mods, 'b.jar');
    var calls = 0;
    Map<String, String>? received;
    final r = await applyModpackHardcodedTexts(
      modsDir: mods.path,
      backend: (flat) async {
        calls++;
        received = flat;
        return (flat.map((k, v) => MapEntry(k, '译_$v')), const <String>[]);
      },
    );
    expect(calls, 1, reason: '多个 jar 的待译文本应合并成一次请求');
    expect(received!.keys,
        containsAll(['Adds various food related HUD improvements', 'Resources for JourneyMap']));
    expect(r.jars, 2);
    expect(r.translated, greaterThanOrEqualTo(4));
    expect(_entry(a, 'META-INF/neoforge.mods.toml'), contains('译_Adds various'));
    expect(_entry(b, 'META-INF/neoforge.mods.toml'), contains('译_Adds various'));
  });

  test('没有 mods 目录时安静返回空结果', () async {
    final r = await applyModpackHardcodedTexts(
      modsDir: '${tmp.path}${Platform.pathSeparator}nope',
      backend: _fakeBackend,
    );
    expect(r.isEmpty, isTrue);
    expect(r.jars, 0);
  });

  test('重打包跳过「有活体孪生」的 jar.disabled，保留作者刻意禁用的', () async {
    final root = Directory('${tmp.path}${Platform.pathSeparator}pack')
      ..createSync(recursive: true);
    final mods = Directory('${root.path}${Platform.pathSeparator}mods')
      ..createSync();
    // 流水线备份：有同名活 jar
    File('${mods.path}${Platform.pathSeparator}a.jar')
        .writeAsBytesSync(ZipEncoder().encode(Archive()
          ..addFile(ArchiveFile.string('x.txt', '1'))));
    File('${mods.path}${Platform.pathSeparator}a.jar.disabled')
        .writeAsBytesSync(ZipEncoder().encode(Archive()
          ..addFile(ArchiveFile.string('x.txt', '1'))));
    // 作者禁用：没有同名活 jar
    File('${mods.path}${Platform.pathSeparator}b.jar.disabled')
        .writeAsBytesSync(ZipEncoder().encode(Archive()
          ..addFile(ArchiveFile.string('x.txt', '1'))));

    final out = '${tmp.path}${Platform.pathSeparator}out.zip';
    final (path, msg) = await packModpack(root.path, out, kind: 'zip');
    expect(path, isNotNull, reason: msg);

    final names = ZipDecoder()
        .decodeBytes(File(out).readAsBytesSync())
        .files
        .map((f) => f.name)
        .toSet();
    expect(names, contains('mods/a.jar'));
    expect(names, isNot(contains('mods/a.jar.disabled')),
        reason: '流水线备份不该进包');
    expect(names, contains('mods/b.jar.disabled'),
        reason: '作者刻意禁用的 Mod 必须保留');
  });
}
