// 汉化包/写回产物必须保留 jar 自带 zh_cn 里 en_us 没有的「额外官方中文」：
// zh_cn 是整文件覆盖，丢了这些键会让原本已中文化的条目掉回英文。
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:test/test.dart';

import 'package:mc_localizer_flutter/core/lang_parser.dart';
import 'package:mc_localizer_flutter/core/localizer.dart';
import 'package:mc_localizer_flutter/core/workshop_localizer.dart';

void _writeJar(String path, Map<String, Map<String, String>> langFiles) {
  final archive = Archive();
  langFiles.forEach((entry, dict) {
    final bytes = utf8.encode(const JsonEncoder.withIndent('  ').convert(dict));
    archive.addFile(ArchiveFile(entry, bytes.length, bytes));
  });
  File(path)
    ..parent.createSync(recursive: true)
    ..writeAsBytesSync(ZipEncoder().encode(archive));
}

Map<String, dynamic> _readJsonEntry(String zipPath, String entryName) {
  final archive = ZipDecoder().decodeBytes(File(zipPath).readAsBytesSync());
  for (final f in archive.files) {
    if (f.name == entryName) {
      return jsonDecode(utf8.decode(f.content as List<int>)) as Map<String, dynamic>;
    }
  }
  throw StateError('缺少条目 $entryName');
}

void main() {
  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('extra_zh_test_'));
  tearDown(() {
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  });

  test('serializeLangZh(.lang)：额外键追加在末尾，已存在的键不重复', () {
    final bytes = serializeLangZh(
      {'a': 'Alpha'},
      LangMeta(type: 'lang', order: ['a']),
      {'a': '甲'},
      extra: {'b': '乙', 'a': '重复'},
    );
    expect(utf8.decode(bytes), 'a=甲\nb=乙\n');
  });

  test('serializeLangZh(json)：额外键并入 zh_cn.json', () {
    final bytes = serializeLangZh(
      {'a': 'Alpha'},
      LangMeta(type: 'json'),
      {'a': '甲'},
      extra: {'legacy_tip': '旧版提示'},
    );
    expect(jsonDecode(utf8.decode(bytes)), {'a': '甲', 'legacy_tip': '旧版提示'});
  });

  test('prepareLocalization 收集 jar 自带 zh 的额外中文键（不含英文/空值）', () {
    final jar = '${tmp.path}${Platform.pathSeparator}demo.jar';
    _writeJar(jar, {
      'assets/demo/lang/en_us.json': {'title': 'Demo'},
      'assets/demo/lang/zh_cn.json': {
        'title': '演示',
        'legacy_tip': '旧版提示',
        'legacy_en': 'Only English',
        'legacy_blank': '',
      },
    });
    final prep = prepareLocalization(jar, useFuzzy: false);
    expect(prep.baseTranslations['title'], '演示');
    expect(prep.extraZh, {'legacy_tip': '旧版提示'});
  });

  test('写回 jar：zh_cn 里保留额外官方中文', () async {
    final jar = '${tmp.path}${Platform.pathSeparator}demo.jar';
    _writeJar(jar, {
      'assets/demo/lang/en_us.json': {'title': 'Demo'},
      'assets/demo/lang/zh_cn.json': {
        'title': '演示',
        'legacy_tip': '旧版提示',
      },
    });
    final outDir = Directory('${tmp.path}${Platform.pathSeparator}out')
      ..createSync(recursive: true);
    final result = await localizeSingleJar(
      jar,
      backend: (flat) async => (<String, String>{}, <String>[]),
      useOnlineDict: false,
      outDir: outDir.path,
    );
    final zh = _readJsonEntry(result.outPath, 'assets/demo/lang/zh_cn.json');
    expect(zh['title'], '演示');
    expect(zh['legacy_tip'], '旧版提示');
  });

  test('导出资源包：zh_cn.json 里保留额外官方中文', () async {
    final mods = Directory('${tmp.path}${Platform.pathSeparator}mods')
      ..createSync(recursive: true);
    _writeJar('${mods.path}${Platform.pathSeparator}demo.jar', {
      'assets/demo/lang/en_us.json': {'title': 'Demo'},
      'assets/demo/lang/zh_cn.json': {
        'title': '演示',
        'legacy_tip': '旧版提示',
      },
    });
    final scan = await scanWorkshopDirectory(mods.path, glossary: const {});
    expect(scan.entries, hasLength(1));
    final out = '${tmp.path}${Platform.pathSeparator}out.zip';
    final exported = await exportWorkshopResourcePack(
      scan.entries,
      out,
      packFormat: 22,
    );
    expect(exported.fileCount, 1);
    final zh = _readJsonEntry(out, 'assets/demo/lang/zh_cn.json');
    expect(zh['title'], '演示');
    expect(zh['legacy_tip'], '旧版提示');
  });
}
