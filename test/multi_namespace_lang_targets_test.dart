import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:test/test.dart';

import 'package:mc_localizer_flutter/core/workshop_localizer.dart';

void _writeMultiNamespaceJar(String path) {
  final archive = Archive();
  void addJson(String name, Map<String, String> value) {
    final bytes = utf8.encode(const JsonEncoder().convert(value));
    archive.addFile(ArchiveFile(name, bytes.length, bytes));
  }

  addJson('assets/xaerobetterpvp/lang/en_us.json', {
    'pvp.title': 'PvP Settings',
  });
  addJson('assets/xaerominimap/lang/en_us.json', {
    'minimap.title': 'Minimap Settings',
  });

  final bytes = ZipEncoder().encode(archive);
  File(path)
    ..parent.createSync(recursive: true)
    ..writeAsBytesSync(bytes);
}

void main() {
  late Directory tmp;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('mc_multi_ns_test_');
  });

  tearDown(() {
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  });

  test('同一 JAR 的多个语言命名空间分别进入扫描和资源包导出', () async {
    final modsDir = Directory('${tmp.path}${Platform.pathSeparator}mods')
      ..createSync(recursive: true);
    final jarPath = '${modsDir.path}${Platform.pathSeparator}xaero.jar';
    _writeMultiNamespaceJar(jarPath);

    final scan = await scanWorkshopDirectory(
      modsDir.path,
      glossary: const {},
      useFuzzy: false,
    );

    expect(scan.scannedJars, 1);
    expect(scan.entries, hasLength(2));
    expect(
      scan.entries.map((e) => e.prep?.sourceEntry),
      containsAll([
        'assets/xaerobetterpvp/lang/en_us.json',
        'assets/xaerominimap/lang/en_us.json',
      ]),
    );

    for (final entry in scan.entries) {
      final source = entry.prep!.baseFlat;
      final translated = source.map((key, value) => MapEntry(key, '$value 中文'));
      entry.translations.addAll(translated);
    }

    final outZip = '${tmp.path}${Platform.pathSeparator}pack.zip';
    final exported = await exportWorkshopResourcePack(
      scan.entries,
      outZip,
      packFormat: 22,
    );

    expect(exported.entryCount, 2);
    final archive = ZipDecoder().decodeBytes(File(outZip).readAsBytesSync());
    final names = archive.files.map((f) => f.name).toSet();
    expect(
      names,
      containsAll([
        'assets/xaerobetterpvp/lang/zh_cn.json',
        'assets/xaerominimap/lang/zh_cn.json',
      ]),
    );

    String contentOf(String name) {
      final file = archive.files.firstWhere((f) => f.name == name);
      return utf8.decode(file.content as List<int>);
    }

    expect(
      contentOf('assets/xaerobetterpvp/lang/zh_cn.json'),
      contains('PvP Settings 中文'),
    );
    expect(
      contentOf('assets/xaerominimap/lang/zh_cn.json'),
      contains('Minimap Settings 中文'),
    );
  });

  test('同一命名空间的 json/lang 旧格式变体只选择一个语言目标', () async {
    final modsDir = Directory('${tmp.path}${Platform.pathSeparator}mods')
      ..createSync(recursive: true);
    final archive = Archive();
    final jsonBytes = utf8.encode(jsonEncode({'demo.title': 'Title'}));
    final langBytes = utf8.encode('demo.title=Title\n');
    archive.addFile(
      ArchiveFile('assets/demo/lang/en_us.json', jsonBytes.length, jsonBytes),
    );
    archive.addFile(
      ArchiveFile('assets/demo/lang/en_us.lang', langBytes.length, langBytes),
    );
    final jarPath = '${modsDir.path}${Platform.pathSeparator}legacy.jar';
    File(jarPath).writeAsBytesSync(ZipEncoder().encode(archive));

    final scan = await scanWorkshopDirectory(
      modsDir.path,
      glossary: const {},
      useFuzzy: false,
    );

    expect(scan.entries, hasLength(1));
    expect(
      scan.entries.single.prep?.sourceEntry,
      'assets/demo/lang/en_us.json',
    );
  });
}
