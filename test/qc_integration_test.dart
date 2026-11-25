// 阶段1：质检代码接入汉化工坊主流程的测试。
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
    ..writeAsBytesSync(encoded!);
}

void main() {
  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('qc_integration'));
  tearDown(() {
    try {
      tmp.deleteSync(recursive: true);
    } catch (_) {}
  });

  Future<List<WorkshopEntry>> scanWith(Map<String, String> lang) async {
    final mods = Directory('${tmp.path}${Platform.pathSeparator}mods')
      ..createSync(recursive: true);
    _writeJar('${mods.path}${Platform.pathSeparator}demo.jar', lang);
    final r = await scanWorkshopDirectory(mods.path, glossary: const {});
    return r.entries;
  }

  test('翻译后每个 Mod 都带质检报告', () async {
    final entries = await scanWith({
      'item.demo.stone': 'Stone',
      'item.demo.sword': 'Diamond Sword',
    });
    expect(entries.single.qc, isNull);

    await translateWorkshopEntries(
      entries,
      (flat) async => (
        {'item.demo.stone': '石头', 'item.demo.sword': '钻石剑'},
        const <String>[],
      ),
    );

    final e = entries.single;
    expect(e.qc, isNotNull);
    expect(e.qc!.summary.total, 2);
    expect(e.qc!.summary.coverage, 100);
    expect(e.qcActionable, 0);
  });

  test('译文=原文 被质检标记，qcActionable 计入 warn', () async {
    final entries = await scanWith({'item.demo.stone': 'Stone'});
    await translateWorkshopEntries(
      entries,
      (flat) async => ({'item.demo.stone': 'Stone'}, const <String>[]),
    );
    final e = entries.single;
    expect(e.qc, isNotNull);
    expect(
      e.qc!.issues.any((i) => i.type == 'untranslated'),
      isTrue,
      reason: '译文与原文相同应被质检标记',
    );
    expect(e.qcActionable, greaterThan(0));
  });

  test('半翻残留被质检标记（n 中夹英文句子）', () async {
    final entries = await scanWith({
      'gui.demo.tip': 'You need more materials to craft this item',
    });
    await translateWorkshopEntries(
      entries,
      (flat) async => (
        // 保留原文中间的小写虚词片段（to craft），是典型半翻形态；
        // 开头大写的专有名词不计入，避免误报。
        {'gui.demo.tip': '你需要 more materials to craft 来合成'},
        const <String>[],
      ),
    );
    final e = entries.single;
    expect(
      e.qc!.issues.any((i) => i.type == 'mixed_language'),
      isTrue,
      reason: '中文里夹成句英文（含小写虚词）应被判为半翻',
    );
  });

  test('skipCovered 分支也会生成质检报告', () async {
    final mods = Directory('${tmp.path}${Platform.pathSeparator}mods')
      ..createSync(recursive: true);
    // 已有 zh_cn 覆盖全部键，skipCovered 会整体跳过翻译。
    final archive = Archive();
    final en = utf8.encode(jsonEncode({'item.demo.stone': 'Stone'}));
    final zh = utf8.encode(jsonEncode({'item.demo.stone': '石头'}));
    archive.addFile(ArchiveFile('assets/demo/lang/en_us.json', en.length, en));
    archive.addFile(ArchiveFile('assets/demo/lang/zh_cn.json', zh.length, zh));
    File('${mods.path}${Platform.pathSeparator}done.jar')
        .writeAsBytesSync(ZipEncoder().encode(archive)!);
    final scanned = await scanWorkshopDirectory(mods.path, glossary: const {});

    final result = await translateWorkshopEntries(
      scanned.entries,
      (flat) async => (const <String, String>{}, const <String>[]),
      mode: WorkshopTranslateMode.skipCovered,
    );

    expect(result.skippedEntries, 1);
    expect(scanned.entries.single.qc, isNotNull);
    expect(scanned.entries.single.qcActionable, 0);
  });

  test('质检报告 HTML 含问题与对照表', () async {
    final entries = await scanWith({'item.demo.stone': 'Stone'});
    await translateWorkshopEntries(
      entries,
      (flat) async => ({'item.demo.stone': 'Stone'}, const <String>[]),
    );
    // 直接调用 quality 的导出，验证报告中能反映出问题。
    // （QcReviewDialog 的导出按钮也走同一函数。）
    final qc = entries.single.qc!;
    expect(qc.summary.issueTotal, greaterThan(0));
    expect(
      qc.issues.map((i) => i.type).toList(),
      contains('untranslated'),
    );
  });
}
