// 汉化工坊核心流程测试：扫描 JAR → 翻译校验 → 导出资源包。
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:mc_localizer_flutter/core/workshop_localizer.dart';
import 'package:test/test.dart';

void _writeJar(String path, Map<String, String> lang) {
  final archive = Archive();
  final bytes = utf8.encode(const JsonEncoder.withIndent('  ').convert(lang));
  archive.addFile(ArchiveFile('assets/demo/lang/en_us.json', bytes.length, bytes));
  final encoded = ZipEncoder().encode(archive);
  File(path)
    ..parent.createSync(recursive: true)
    ..writeAsBytesSync(encoded);
}

ArchiveFile? _find(Archive archive, String name) {
  for (final file in archive.files) {
    if (file.name == name) return file;
  }
  return null;
}

/// 构造同时带原文与已有中文语言文件的 JAR，用于测试增量策略。
void _writeJarWithZh(
  String path,
  Map<String, String> en,
  Map<String, String> zh,
) {
  final archive = Archive();
  void add(String name, Map<String, String> lang) {
    final bytes = utf8.encode(const JsonEncoder.withIndent('  ').convert(lang));
    archive.addFile(ArchiveFile(name, bytes.length, bytes));
  }

  add('assets/demo/lang/en_us.json', en);
  add('assets/demo/lang/zh_cn.json', zh);
  final encoded = ZipEncoder().encode(archive);
  File(path)
    ..parent.createSync(recursive: true)
    ..writeAsBytesSync(encoded);
}

void main() {
  late Directory tmp;

  setUp(() => tmp = Directory.systemTemp.createTempSync('workshop_test'));
  tearDown(() {
    try {
      tmp.deleteSync(recursive: true);
    } catch (_) {}
  });

  test('扫描 Mod 目录提取语言条目并跳过无语言文件 JAR', () async {
    final mods = Directory('${tmp.path}${Platform.pathSeparator}mods')
      ..createSync(recursive: true);
    _writeJar('${mods.path}${Platform.pathSeparator}demo.jar', {
      'item.demo.stone': 'Stone %s',
      'block.demo.dirt': 'Dirt',
    });
    final broken = File('${mods.path}${Platform.pathSeparator}broken.jar')
      ..writeAsBytesSync(const [1, 2, 3]);

    final result = await scanWorkshopDirectory(
      mods.path,
      glossary: const {},
    );

    expect(result.scannedJars, 2);
    expect(result.entries.length, 2);
    final demo = result.entries.firstWhere((e) => e.name == 'demo.jar');
    expect(demo.totalKeys, 2);
    expect(demo.remaining['item.demo.stone'], 'Stone %s');
    final failed = result.entries.firstWhere((e) => e.name == 'broken.jar');
    expect(failed.status, WorkshopEntryStatus.failed);
    expect(broken.existsSync(), isTrue);
  });

  test('翻译后占位符校验：合法译文写入，缺失占位符被拦截', () async {
    final mods = Directory('${tmp.path}${Platform.pathSeparator}mods')
      ..createSync(recursive: true);
    _writeJar('${mods.path}${Platform.pathSeparator}demo.jar', {
      'item.demo.stone': 'Stone %s',
      'item.demo.bad': 'Hello %s',
    });
    final result = await scanWorkshopDirectory(
      mods.path,
      glossary: const {},
    );

    final translateResult = await translateWorkshopEntries(
      result.entries,
      (flat) async => (
        {
          'item.demo.stone': '石头 %s',
          'item.demo.bad': '你好', // 丢失 %s，应被拦截
        },
        const <String>[],
      ),
    );

    final entry = result.entries.single;
    expect(translateResult.appliedKeys, 1);
    expect(translateResult.rejectedKeys, 1);
    expect(entry.translations['item.demo.stone'], '石头 %s');
    expect(entry.translations.containsKey('item.demo.bad'), isFalse);
    expect(entry.warnings, isNotEmpty);
  });

  test('导出标准资源包：pack.mcmeta 与 zh_cn.json 可解码', () async {
    final mods = Directory('${tmp.path}${Platform.pathSeparator}mods')
      ..createSync(recursive: true);
    _writeJar('${mods.path}${Platform.pathSeparator}demo.jar', {
      'item.demo.stone': 'Stone',
    });
    final result = await scanWorkshopDirectory(
      mods.path,
      glossary: const {'Stone': '石头'},
    );
    final out =
        '${tmp.path}${Platform.pathSeparator}out${Platform.pathSeparator}zh.zip';

    final exported = await exportWorkshopResourcePack(
      result.entries,
      out,
      packFormat: 26,
    );

    expect(exported.fileCount, 1);
    expect(File(out).existsSync(), isTrue);
    final archive = ZipDecoder().decodeBytes(File(out).readAsBytesSync());
    final meta = _find(archive, 'pack.mcmeta');
    final lang = _find(archive, 'assets/demo/lang/zh_cn.json');
    expect(meta, isNotNull);
    expect(lang, isNotNull);
    final metaJson = jsonDecode(
      utf8.decode(meta!.content as List<int>),
    ) as Map<String, dynamic>;
    expect((metaJson['pack'] as Map)['pack_format'], 26);
    expect(utf8.decode(lang!.content as List<int>), contains('石头'));
  });

  test('重复导出同名 zip 会先备份旧文件，不静默覆盖', () async {
    final mods = Directory('${tmp.path}${Platform.pathSeparator}mods')
      ..createSync(recursive: true);
    _writeJar('${mods.path}${Platform.pathSeparator}demo.jar', {
      'item.demo.stone': 'Stone',
    });
    final result = await scanWorkshopDirectory(mods.path, glossary: const {});
    final out =
        '${tmp.path}${Platform.pathSeparator}out${Platform.pathSeparator}zh.zip';

    final first = await exportWorkshopResourcePack(
      result.entries,
      out,
      packFormat: 22,
    );
    expect(first.backupPath, isNull);

    final second = await exportWorkshopResourcePack(
      result.entries,
      out,
      packFormat: 22,
    );
    expect(second.backupPath, isNotNull);
    expect(File(second.backupPath!).existsSync(), isTrue);
    expect(second.warnings, contains(startsWith('原文件已备份：')));
    expect(File(out).existsSync(), isTrue);
  });

  test('collectWorkshopLearnedTerms 只收集已翻译成中文的词条', () async {
    final mods = Directory('${tmp.path}${Platform.pathSeparator}mods')
      ..createSync(recursive: true);
    _writeJar('${mods.path}${Platform.pathSeparator}demo.jar', {
      'item.demo.stone': 'Stone',
      'item.demo.copper': 'Copper',
    });
    final result = await scanWorkshopDirectory(
      mods.path,
      glossary: const {},
    );
    final entry = result.entries.single;
    entry.translations['item.demo.stone'] = '石头';
    entry.translations['item.demo.copper'] = 'Copper';

    final learned = collectWorkshopLearnedTerms(result.entries);
    expect(learned, {'item.demo.stone': '石头'});
  });

  test('pack_format 根据 MC 版本推导（资源包，非数据包）', () {
    expect(workshopPackFormatForVersion('1.12.2'), 3);
    expect(workshopPackFormatForVersion('1.15.2'), 5);
    expect(workshopPackFormatForVersion('1.19.2'), 9);
    expect(workshopPackFormatForVersion('1.19.3'), 12);
    expect(workshopPackFormatForVersion('1.19.4'), 13);
    expect(workshopPackFormatForVersion('1.20.1'), 15);
    expect(workshopPackFormatForVersion('1.20.2'), 18);
    expect(workshopPackFormatForVersion('1.20.3'), 22);
    expect(workshopPackFormatForVersion('1.20.4'), 22);
    expect(workshopPackFormatForVersion('1.20.6'), 32);
    expect(workshopPackFormatForVersion('1.21'), 34);
    expect(workshopPackFormatForVersion('1.21.1'), 34);
    expect(workshopPackFormatForVersion('1.21.3'), 42);
    expect(workshopPackFormatForVersion('1.21.4'), 46);
    expect(workshopPackFormatForVersion('1.21.8'), 64);
    expect(workshopPackFormatForVersion('未知'), 22);
    expect(workshopPackFormatForVersion(''), 22);
  });

  test('增量模式名序列化往返，未知值安全回退 append', () {
    for (final m in WorkshopTranslateMode.values) {
      expect(workshopTranslateModeFromName(workshopTranslateModeName(m)), m);
    }
    expect(workshopTranslateModeFromName(null), WorkshopTranslateMode.append);
    expect(
      workshopTranslateModeFromName('unknown'),
      WorkshopTranslateMode.append,
    );
  });

  test('append 模式只翻未译条目，保留已有中文', () async {
    final mods = Directory('${tmp.path}${Platform.pathSeparator}mods')
      ..createSync(recursive: true);
    _writeJarWithZh(
      '${mods.path}${Platform.pathSeparator}demo.jar',
      {'k.apple': 'Apple', 'k.banana': 'Banana'},
      {'k.apple': '旧苹果'},
    );
    final result = await scanWorkshopDirectory(mods.path, glossary: const {});
    final entry = result.entries.single;
    expect(entry.existingKeys, 1);
    // remaining = 真正还缺中文的键：jar 里已有官方中文的 k.apple 不再计入，
    // 所以待译只有 k.banana（工作坊列的「待翻译 N 条」也随之更准）。
    expect(entry.remaining.keys, {'k.banana'});

    Map<String, String>? received;
    final r = await translateWorkshopEntries(
      result.entries,
      (flat) async {
        received = Map.of(flat);
        return ({'k.banana': '香蕉'}, const <String>[]);
      },
      mode: WorkshopTranslateMode.append,
    );

    expect(received, {'k.banana': 'Banana'});
    expect(entry.translations['k.apple'], '旧苹果');
    expect(entry.translations['k.banana'], '香蕉');
    expect(r.appliedKeys, 1);
    expect(r.skippedEntries, 0);
    expect(r.overwrittenKeys, 0);
  });

  test('skipCovered 模式跳过覆盖率达阈值的 Mod 且不调用后端', () async {
    final mods = Directory('${tmp.path}${Platform.pathSeparator}mods')
      ..createSync(recursive: true);
    _writeJarWithZh(
      '${mods.path}${Platform.pathSeparator}high.jar',
      {for (var i = 0; i < 10; i++) 'k.high.$i': 'High $i'},
      {for (var i = 0; i < 9; i++) 'k.high.$i': '高 $i'},
    );
    _writeJarWithZh(
      '${mods.path}${Platform.pathSeparator}low.jar',
      {'k.low': 'Low'},
      const {},
    );
    final result = await scanWorkshopDirectory(mods.path, glossary: const {});
    final highEntry = result.entries.firstWhere((e) => e.name == 'high.jar');
    final lowEntry = result.entries.firstWhere((e) => e.name == 'low.jar');
    expect(highEntry.coverage, closeTo(0.9, 0.0001));
    expect(lowEntry.coverage, 0);

    var calls = 0;
    final r = await translateWorkshopEntries(
      result.entries,
      (flat) async {
        calls++;
        return ({for (final k in flat.keys) k: '已译'}, const <String>[]);
      },
      mode: WorkshopTranslateMode.skipCovered,
    );

    expect(calls, 1); // 只有 low.jar 调用了后端
    expect(r.skippedEntries, 1);
    expect(r.changedEntries, 1);
    expect(highEntry.status, WorkshopEntryStatus.done);
    expect(highEntry.translations['k.high.0'], '高 0'); // 旧译文保留
    expect(lowEntry.translations['k.low'], '已译');
  });

  test('force 模式全量重译并统计被覆盖的旧译文', () async {
    final mods = Directory('${tmp.path}${Platform.pathSeparator}mods')
      ..createSync(recursive: true);
    _writeJarWithZh(
      '${mods.path}${Platform.pathSeparator}demo.jar',
      {'k.apple': 'Apple', 'k.banana': 'Banana'},
      {'k.apple': '旧苹果'},
    );
    final result = await scanWorkshopDirectory(mods.path, glossary: const {});
    final entry = result.entries.single;

    Map<String, String>? received;
    final r = await translateWorkshopEntries(
      result.entries,
      (flat) async {
        received = Map.of(flat);
        return (
          {'k.apple': '新苹果', 'k.banana': '香蕉'},
          const <String>[],
        );
      },
      mode: WorkshopTranslateMode.force,
    );

    expect(received, {'k.apple': 'Apple', 'k.banana': 'Banana'});
    expect(r.appliedKeys, 2);
    expect(r.overwrittenKeys, 1);
    expect(entry.translations['k.apple'], '新苹果');
    expect(entry.translations['k.banana'], '香蕉');
    expect(entry.doneKeys, 2);
  });

  test('后台 isolate 扫描：结果按路径顺序回传，坏包只影响自己，进度逐个上报', () async {
    final mods = Directory('${tmp.path}${Platform.pathSeparator}mods')
      ..createSync(recursive: true);
    final sep = Platform.pathSeparator;
    _writeJar('${mods.path}${sep}a.jar', {'k.a': 'Stone'});
    File('${mods.path}${sep}broken.jar').writeAsBytesSync(const [1, 2, 3]);
    _writeJar('${mods.path}${sep}z.jar', {'k.z': 'Iron Sword'});

    // 词库带一条模糊可用的术语：验证隔离环境里索引照样生效。
    final progress = <String>[];
    final result = await scanWorkshopDirectory(
      mods.path,
      glossary: const {'Stone': '石头'},
      progressCb: (done, total) => progress.add('$done/$total'),
    );

    expect(result.scannedJars, 3);
    expect(result.failed, 1);
    expect(result.entries.map((e) => e.name).toList(), [
      'a.jar',
      'broken.jar',
      'z.jar',
    ]);
    final a = result.entries.first;
    expect(a.status, WorkshopEntryStatus.done, reason: '唯一词条被词库精确预填，无需再翻译');
    expect(a.prefilledKeys, 1, reason: '精确命中词库的条目应在 worker 里完成预填');
    expect(a.translations['k.a'], '石头');
    final z = result.entries.last;
    expect(z.remaining['k.z'], 'Iron Sword');
    expect(result.entries[1].status, WorkshopEntryStatus.failed);
    expect(progress, ['1/3', '2/3', '3/3']);
  });
}
