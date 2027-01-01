import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:test/test.dart';

import 'package:mc_localizer_flutter/core/localized_marker.dart'
    show readMarkerFromJar;
import 'package:mc_localizer_flutter/core/jar_utils.dart'
    show readEntry, zhEntryName;
import 'package:mc_localizer_flutter/core/localizer.dart';
import 'package:mc_localizer_flutter/core/workshop_localizer.dart';
import 'package:mc_localizer_flutter/core/app_config.dart';
import 'package:mc_localizer_flutter/core/one_click_flow.dart';

/// 直接按「命名空间 → 英文条目」写一个多命名空间 JAR。
void _writeJar(String path, Map<String, Map<String, String>> namespaces) {
  final archive = Archive();
  namespaces.forEach((ns, entries) {
    final bytes = utf8.encode(const JsonEncoder().convert(entries));
    archive.addFile(
      ArchiveFile('assets/$ns/lang/en_us.json', bytes.length, bytes),
    );
  });
  File(path)
    ..parent.createSync(recursive: true)
    ..writeAsBytesSync(ZipEncoder().encode(archive));
}

void _writeMultiNamespaceJar(String path) {
  _writeJar(path, {
    'xaerobetterpvp': {'pvp.title': 'PvP Settings'},
    'xaerominimap': {'minimap.title': 'Minimap Settings'},
  });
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
    // 同一 JAR 的两个语言目标必须可区分（校对写回按 key，不按 path）。
    expect(scan.entries.map((e) => e.key).toSet(), hasLength(2));
    expect(
      scan.entries.map((e) => e.displayName),
      containsAll(['xaero.jar · xaerobetterpvp', 'xaero.jar · xaerominimap']),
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

  test('实例一键汉化：多命名空间全部进资源包，Mod 数按 JAR 去重', () async {
    final sep = Platform.pathSeparator;
    final instance = Directory('${tmp.path}${sep}instance')
      ..createSync(recursive: true);
    final modsDir = Directory('${instance.path}${sep}mods')
      ..createSync(recursive: true);
    _writeMultiNamespaceJar('${modsDir.path}${sep}xaero.jar');

    final cfg = AppConfig(dataDir: '${tmp.path}${sep}data')
      ..useBuiltinGlossary = false;
    final result = await runInstanceOneClickLocalize(
      cfg: cfg,
      instanceDir: instance.path,
      gameVersion: '1.20.4',
      selection: const InstanceLocalizeSelection.none().copyWith(mods: true),
      backend: (flat) async =>
          (flat.map((k, v) => MapEntry(k, '中文：$v')), const <String>[]),
    );

    expect(result.ok, isTrue, reason: result.error);
    expect(result.modCount, 1, reason: '一个 JAR 两个命名空间仍只算 1 个 Mod');
    expect(result.appliedKeys, 2);
    final packDir = Directory(result.packPath!);
    for (final ns in ['xaerobetterpvp', 'xaerominimap']) {
      expect(
        File(
          [packDir.path, 'assets', ns, 'lang', 'zh_cn.json'].join(sep),
        ).existsSync(),
        isTrue,
        reason: '$ns 的中文语言文件应进入资源包',
      );
    }
  });

  test('localizeSingleJar：多命名空间 JAR 一次写回全部 zh_cn，同名键不串写', () async {
    final jar = '${tmp.path}${Platform.pathSeparator}xaero.jar';
    _writeJar(jar, {
      'xaerominimap': {'title': 'Minimap', 'common': 'Shared A'},
      'xaerobetterpvp': {'title': 'PvP', 'common': 'Shared B'},
    });
    final res = await localizeSingleJar(
      jar,
      backend: (flat) async =>
          (flat.map((k, v) => MapEntry(k, '中文：$v')), const <String>[]),
      outDir: tmp.path,
      mergeBackToGlossary: false,
      useOnlineDict: false,
    );
    expect(res.totalKeys, 4);
    expect(res.translatedKeys, 4);
    expect(res.untranslated, isEmpty);

    Map<String, dynamic> zh(String ns) => jsonDecode(
      utf8.decode(
        readEntry(res.outPath, zhEntryName('assets/$ns/lang/en_us.json')),
      ),
    ) as Map<String, dynamic>;
    expect(zh('xaerominimap')['title'], '中文：Minimap');
    expect(zh('xaerominimap')['common'], '中文：Shared A');
    expect(zh('xaerobetterpvp')['title'], '中文：PvP');
    expect(zh('xaerobetterpvp')['common'], '中文：Shared B');

    // 汉化指纹记录全部写入的语言条目
    final marker = readMarkerFromJar(res.outPath);
    expect(marker, isNotNull);
    expect(marker!.lang, contains('xaerominimap/lang/zh_cn.json'));
    expect(marker.lang, contains('xaerobetterpvp/lang/zh_cn.json'));
  });

  test('次要命名空间解析失败：其余目标照常处理并给出告警', () async {
    final jar = '${tmp.path}${Platform.pathSeparator}broken_ns.jar';
    final archive = Archive();
    void add(String name, List<int> bytes) =>
        archive.addFile(ArchiveFile(name, bytes.length, bytes));
    add(
      'assets/good/lang/en_us.json',
      utf8.encode(jsonEncode({'title': 'Good'})),
    );
    add('assets/bad/lang/en_us.json', utf8.encode('{not valid json'));
    File(jar).writeAsBytesSync(ZipEncoder().encode(archive));

    final outcome = await prepareLocalizationInIsolate(jar);
    expect(outcome.preps, hasLength(1));
    expect(outcome.preps.single.sourceEntry, 'assets/good/lang/en_us.json');
    expect(outcome.warnings, hasLength(1));
    expect(outcome.warnings.single, contains('bad'));

    // 工坊扫描同样带出告警，而不是静默跳过
    final modsDir = Directory('${tmp.path}${Platform.pathSeparator}mods')
      ..createSync(recursive: true);
    File(jar).copySync('${modsDir.path}${Platform.pathSeparator}broken_ns.jar');
    final scan = await scanWorkshopDirectory(
      modsDir.path,
      glossary: const {},
      useFuzzy: false,
    );
    expect(scan.entries, hasLength(1));
    expect(scan.warnings, hasLength(1));
    expect(
      scan.warnings.single,
      allOf(contains('broken_ns.jar'), contains('bad')),
    );
  });
}
