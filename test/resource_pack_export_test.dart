// 资源包输出模式核心回归：从 prep + 译文导出标准 ZIP，原 JAR 与 .disabled 零改动。
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:test/test.dart';

import 'package:mc_localizer_flutter/core/localizer.dart';
import 'package:mc_localizer_flutter/core/resource_pack_export.dart';

void _writeJar(String path, Map<String, String> lang) {
  final archive = Archive();
  final bytes = utf8.encode(const JsonEncoder.withIndent('  ').convert(lang));
  archive.addFile(ArchiveFile('assets/demo/lang/en_us.json', bytes.length, bytes));
  File(path)
    ..parent.createSync(recursive: true)
    ..writeAsBytesSync(ZipEncoder().encode(archive)!);
}

ArchiveFile? _find(Archive archive, String name) {
  for (final f in archive.files) {
    if (f.name == name) return f;
  }
  return null;
}

void main() {
  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('mc_rp_test_'));
  tearDown(() {
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  });

  test('导出资源包：ZIP 含 pack.mcmeta 与 zh_cn.json，原 JAR 字节不变', () async {
    final jar = '${tmp.path}${Platform.pathSeparator}demo.jar';
    _writeJar(jar, {'item.demo.stone': 'Stone'});
    final original = File(jar).readAsBytesSync();
    final prep = prepareLocalization(
      jar,
      glossary: const {'Stone': '石头'},
      useFuzzy: false,
    );
    final out = '${tmp.path}${Platform.pathSeparator}out${Platform.pathSeparator}zh.zip';

    final outcome = await exportTranslationResourcePack(
      [ResourcePackExportItem(jarPath: jar, prep: prep, translations: {'item.demo.stone': '石头'})],
      out,
      packFormat: 22,
      glossary: const {},
      mergeBackToGlossary: true,
    );

    expect(outcome.entryCount, 1);
    expect(outcome.totalKeys, 1);
    expect(outcome.untranslated, isEmpty);
    expect(outcome.mergedGlossary?['Stone'], '石头');
    expect(File(jar).readAsBytesSync(), original);
    expect(File('$jar.disabled').existsSync(), isFalse);

    final archive = ZipDecoder().decodeBytes(File(out).readAsBytesSync());
    expect(_find(archive, 'pack.mcmeta'), isNotNull);
    final lang = _find(archive, 'assets/demo/lang/zh_cn.json');
    expect(lang, isNotNull);
    expect(utf8.decode(lang!.content as List<int>), contains('石头'));

    final meta = jsonDecode(
      utf8.decode(_find(archive, 'pack.mcmeta')!.content as List<int>),
    ) as Map<String, dynamic>;
    expect((meta['pack'] as Map)['pack_format'], 22);
  });

  test('两个条目合并导出一个 ZIP', () async {
    final mods = Directory('${tmp.path}${Platform.pathSeparator}mods')
      ..createSync(recursive: true);
    final jars = [
      '${mods.path}${Platform.pathSeparator}a.jar',
      '${mods.path}${Platform.pathSeparator}b.jar',
    ];
    for (final jar in jars) {
      _writeJar(jar, {'item.demo.stone': 'Stone'});
    }
    final items = [
      for (final jar in jars)
        ResourcePackExportItem(
          jarPath: jar,
          prep: prepareLocalization(jar, useFuzzy: false),
          translations: {'item.demo.stone': '石头'},
        ),
    ];
    final out = '${tmp.path}${Platform.pathSeparator}batch.zip';
    final outcome = await exportTranslationResourcePack(
      items,
      out,
      packFormat: 22,
    );
    expect(outcome.entryCount, 1);
    expect(outcome.warnings, isNotEmpty, reason: '同名 modid 路径冲突应给出提示');
  });
}
