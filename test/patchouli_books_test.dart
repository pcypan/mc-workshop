/// Patchouli 手册解析 / 写回 / 宏保护回归。
/// 用临时 jar（archive 构造）做端到端验证，不依赖网络。
library;

import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/jar_utils.dart'
    show JarBackupMode, restoreBackup;
import 'package:mc_localizer_flutter/core/patchouli_books.dart';

void main() {
  group('extractPatchouliTexts', () {
    test('提取 book.json 的 name / description / landingText', () {
      final json = jsonDecode('''
      {
        "name": "The Ancient Guide",
        "description": "A comprehensive guide to ancient magic",
        "landingText": ["Welcome traveler", "Read the chapters"],
        "version": "1.0.0",
        "version_str": "2.4"
      }
      ''') as Map<String, dynamic>;
      final texts = extractPatchouliTexts(json);
      final sources = texts.map((t) => t.source).toList();
      expect(sources, contains('The Ancient Guide'));
      expect(sources, contains('A comprehensive guide to ancient magic'));
      expect(sources, contains('Welcome traveler'));
      expect(sources, contains('Read the chapters'));
      // version / version_str 不是展示字段，不提取
      expect(sources, isNot(contains('2.4')));
    });

    test('提取 entry 的 pages[].text（字符串与文本组件）', () {
      final json = jsonDecode('''
      {
        "name": "Getting Started",
        "icon": "minecraft:book",
        "category": "basics",
        "pages": [
          { "type": "text", "text": "This is the first page of the guide" },
          { "type": "text", "text": ["Second page line", "Another line"] },
          { "type": "image", "image": "guide:textures/img.png" }
        ]
      }
      ''') as Map<String, dynamic>;
      final texts = extractPatchouliTexts(json);
      final sources = texts.map((t) => t.source).toList();
      expect(sources, contains('Getting Started'));
      expect(sources, contains('This is the first page of the guide'));
      expect(sources, contains('Second page line'));
      expect(sources, contains('Another line'));
      // icon / category / image 注册名与路径不提取
      expect(sources, isNot(contains('minecraft:book')));
      expect(sources, isNot(contains('basics')));
      expect(sources, isNot(contains('guide:textures/img.png')));
    });

    test('跳过已有中文与纯标识符', () {
      final json = jsonDecode('''
      {
        "name": "已经是中文",
        "description": "some_snake_case_id",
        "text": "Translate this sentence please"
      }
      ''') as Map<String, dynamic>;
      final texts = extractPatchouliTexts(json);
      expect(texts.length, 1);
      expect(texts.single.source, 'Translate this sentence please');
    });

    test('location 与 path 可用于写回', () {
      final json = jsonDecode('''
      { "pages": [ { "text": "A translatable page" } ] }
      ''') as Map<String, dynamic>;
      final texts = extractPatchouliTexts(json, location: 'entries/a.json');
      final t = texts.single;
      expect(t.location, 'entries/a.json');
      expect(t.path, ['pages', 0, 'text']);
    });
  });

  group('Patchouli 宏保护', () {
    test('protect / restore 往返一致', () {
      const src = r'Open the $(l:entries/foo) to see $(item:minecraft:stone).';
      final (safe, macros) = protectPatchouliMacros(src);
      expect(macros.length, 2);
      expect(macros[0], r'$(l:entries/foo)');
      expect(macros[1], r'$(item:minecraft:stone)');
      expect(safe, isNot(contains(r'$(l:')));
      final restored = restorePatchouliMacros(safe, macros);
      expect(restored, src);
    });

    test('译后新增文字仍保留宏', () {
      const src = r'Click $(b:here) now';
      final (safe, macros) = protectPatchouliMacros(src);
      final fakeTranslated = '请立即点击 $safe 查看';
      final restored = restorePatchouliMacros(fakeTranslated, macros);
      expect(restored, contains(r'$(b:here)'));
      expect(restored, contains('请立即点击'));
    });
  });

  group('端到端 jar 扫描与写回', () {
    late Directory tmp;
    late String jarPath;

    setUp(() {
      tmp = Directory.systemTemp.createTempSync('patchouli_test_');
      final archive = Archive();
      final enbook = jsonEncode({
        'name': 'Ancient Tome',
        'description': 'A book about ancient magic',
        'version': '1.0.0',
      });
      final entry = jsonEncode({
        'name': 'Introduction',
        'pages': [
          {'type': 'text', 'text': 'Welcome to the ancient tome'},
        ],
      });
      archive.addFile(ArchiveFile(
          'assets/testmod/patchouli_books/ancient/book.json',
          utf8.encode(enbook).length,
          utf8.encode(enbook)));
      archive.addFile(ArchiveFile(
          'assets/testmod/patchouli_books/ancient/en_us/entries/intro.json',
          utf8.encode(entry).length,
          utf8.encode(entry)));
      archive.addFile(ArchiveFile(
          'assets/testmod/patchouli_books/ancient/en_us/book.json',
          utf8.encode(enbook).length,
          utf8.encode(enbook)));
      // 一个非 Patchouli 条目，验证重打包后仍在
      archive.addFile(ArchiveFile('assets/testmod/lang/en_us.json', 2, utf8.encode('{}')));
      jarPath = '${tmp.path}${Platform.pathSeparator}testmod.jar';
      File(jarPath).writeAsBytesSync(ZipEncoder().encode(archive)!);
    });

    tearDown(() {
      if (tmp.existsSync()) tmp.deleteSync(recursive: true);
    });

    test('scanPatchouliBooks 找到手册与待译文本', () {
      final result = scanPatchouliBooks(jarPath);
      expect(result.bookIds, contains('ancient'));
      expect(result.files.length, 2); // en_us/book.json + en_us/entries/intro.json
      expect(result.totalTexts, greaterThanOrEqualTo(4));
      // 根 book.json 不在 en_us 下，不扫描
      expect(result.files.any((f) => f.entryName.endsWith('/book.json') &&
          f.entryName.split('/').length == 5), isFalse);
    });

    test('写回生成 zh_cn 条目，原 en_us 与 jar 保留', () async {
      final result = scanPatchouliBooks(jarPath);
      // 给所有 span 填译文
      for (final f in result.files) {
        for (final s in f.spans) {
          s.translation = '译文:${s.source}';
        }
      }
      final backupDir = '${tmp.path}${Platform.pathSeparator}backups';
      final apply = await applyPatchouliTranslations(result.files,
          backupDir: backupDir);
      expect(apply.textsWritten, greaterThanOrEqualTo(4));
      expect(apply.filesWritten, 2);
      expect(apply.backups.length, 1);
      expect(File(apply.backups.single).existsSync(), isTrue);

      final outArchive = ZipDecoder().decodeBytes(File(jarPath).readAsBytesSync());
      final names = outArchive.files.map((f) => f.name).toList();
      expect(names, contains(
          'assets/testmod/patchouli_books/ancient/zh_cn/entries/intro.json'));
      expect(names, contains(
          'assets/testmod/patchouli_books/ancient/en_us/entries/intro.json'));
      expect(names, contains('assets/testmod/lang/en_us.json'));

      final zh = outArchive.files.firstWhere((f) => f.name.endsWith(
          'zh_cn/entries/intro.json'));
      final zhJson = jsonDecode(utf8.decode(zh.content as List<int>));
      expect(zhJson['name'], '译文:Introduction');
      expect(zhJson['pages'][0]['text'], '译文:Welcome to the ancient tome');
    });

    test('backupMode=copyDisabled：原版存同目录 .disabled，文件名不变', () async {
      final result = scanPatchouliBooks(jarPath);
      for (final f in result.files) {
        for (final s in f.spans) {
          s.translation = '译文:${s.source}';
        }
      }
      final before = File(jarPath).readAsBytesSync();
      final apply = await applyPatchouliTranslations(
        result.files,
        backupMode: JarBackupMode.copyDisabled,
      );
      expect(apply.backups.length, 1);
      expect(apply.backups.single, '$jarPath.disabled');
      expect(File('$jarPath.disabled').readAsBytesSync(), before);
      // 写回仍是原文件名，不产生 _zh_cn.jar
      expect(File(jarPath).existsSync(), isTrue);
      expect(File(jarPath.replaceFirst('.jar', '_zh_cn.jar')).existsSync(), isFalse);

      // 一键还原：.disabled 移回原文件、备份被消耗
      final (ok, _) = restoreBackup(jarPath);
      expect(ok, isTrue);
      expect(File(jarPath).readAsBytesSync(), before);
      expect(File('$jarPath.disabled').existsSync(), isFalse);
    });

    test('未填译文的 span 不写入 zh_cn', () async {
      final result = scanPatchouliBooks(jarPath);
      // 全部留空
      final apply = await applyPatchouliTranslations(result.files);
      expect(apply.textsWritten, 0);
      expect(apply.filesWritten, 0);
      final outArchive = ZipDecoder().decodeBytes(File(jarPath).readAsBytesSync());
      expect(outArchive.files.any((f) => f.name.contains('/zh_cn/')), isFalse);
    });
  });
}
