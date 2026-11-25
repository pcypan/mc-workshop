/// FTB Quests 任务文本解析与写回回归。
/// 不依赖网络：用临时目录写 SNBT 文件，验证提取范围、倒序替换、备份。
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/ftb_quests.dart';

void main() {
  group('extractFtbSpans', () {
    test('提取单值 title / description 字段', () {
      final text = '{\n  title: "Welcome to the pack",\n'
          '  description: "A long journey begins"\n}';
      final spans = extractFtbSpans(text);
      expect(spans.length, 2);
      expect(spans.map((s) => s.source), contains('Welcome to the pack'));
      expect(spans.map((s) => s.source), contains('A long journey begins'));
      for (final s in spans) {
        expect(text.substring(s.start, s.end), s.source);
      }
    });

    test('提取数组形式 description 的每一行', () {
      final text = 'description: [ "First line quest", "Second line quest" ]';
      final spans = extractFtbSpans(text);
      expect(spans.length, 2);
      expect(spans.map((s) => s.source), contains('First line quest'));
      expect(spans.map((s) => s.source), contains('Second line quest'));
      for (final s in spans) {
        expect(text.substring(s.start, s.end), s.source);
      }
    });

    test('跳过中文文本与纯 ID（不翻注册名）', () {
      final text = 'title: "已经是中文",\nname: "some_mod_id",\n'
          'description: "Translate this description"';
      final spans = extractFtbSpans(text);
      expect(spans.length, 1);
      expect(spans.single.source, 'Translate this description');
    });

    test('无匹配字段返回空', () {
      expect(extractFtbSpans('{ id: "abc", number: 1 }'), isEmpty);
    });
  });

  test('scanFtbQuests 扫描标准与 FTBI 目录', () {
    final tmp = Directory.systemTemp.createTempSync('ftb_scan');
    addTearDown(() {
      try {
        tmp.deleteSync(recursive: true);
      } catch (_) {}
    });
    for (final sub in ['quests', 'normal']) {
      final dir = Directory(
          '${tmp.path}${Platform.pathSeparator}config${Platform.pathSeparator}ftbquests${Platform.pathSeparator}$sub')
        ..createSync(recursive: true);
      File('${dir.path}${Platform.pathSeparator}chapter.snbt').writeAsStringSync(
          'title: "Chapter $sub"\ndescription: "Do the thing"');
    }
    final result = scanFtbQuests(tmp.path);
    expect(result.files.length, 2);
    expect(result.totalTexts, 4);
  });

  test('applyFtbTranslations 倒序写回且备份，不串位', () async {
    final tmp = Directory.systemTemp.createTempSync('ftb_apply');
    addTearDown(() {
      try {
        tmp.deleteSync(recursive: true);
      } catch (_) {}
    });
    final path = '${tmp.path}${Platform.pathSeparator}quests.snbt';
    final original = 'title: "Alpha quest"\ndescription: "Beta journey"';
    File(path).writeAsStringSync(original);

    final spans = extractFtbSpans(original);
    expect(spans.length, 2);
    spans[0].translation = '阿法任务';
    spans[1].translation = '贝塔旅程';
    final file = FtbQuestFile(path: path, original: original, spans: spans);

    final result = await applyFtbTranslations([file]);
    expect(result.filesWritten, 1);
    expect(result.textsWritten, 2);
    expect(result.backups.length, 1);
    expect(File(result.backups.single).readAsStringSync(), original);

    final written = File(path).readAsStringSync();
    expect(written, contains('title: "阿法任务"'));
    expect(written, contains('description: "贝塔旅程"'));
  });

  test('备份统一为 .disabled 且已存在时复用首份不重复覆盖', () async {
    final tmp = Directory.systemTemp.createTempSync('ftb_disabled');
    addTearDown(() {
      try {
        tmp.deleteSync(recursive: true);
      } catch (_) {}
    });
    final path = '${tmp.path}${Platform.pathSeparator}quests.snbt';
    final original = 'title: "Alpha quest"';
    File(path).writeAsStringSync(original);

    final first = FtbQuestFile(
      path: path,
      original: original,
      spans: [for (final s in extractFtbSpans(original)) s..translation = '首次译文'],
    );
    final r1 = await applyFtbTranslations([first]);
    expect(r1.backups.single, '$path.disabled');
    expect(File('$path.disabled').readAsStringSync(), original);

    // 第二次写回：.disabled 已存在，应保留最初原文，不生成 .bak(1)。
    // 用原始文本构造 spans（offset 针对原文），避免从已写回文本二次提取失真。
    final second = FtbQuestFile(
      path: path,
      original: original,
      spans: [for (final s in extractFtbSpans(original)) s..translation = '二次译文'],
    );
    final r2 = await applyFtbTranslations([second]);
    expect(r2.backups.single, '$path.disabled');
    expect(File('$path.disabled').readAsStringSync(), original);
    expect(File('$path.bak').existsSync(), isFalse);
    expect(File('$path.bak(1)').existsSync(), isFalse);
  });

  test('写回时译文里的引号被转义，不破坏 SNBT', () async {
    final tmp = Directory.systemTemp.createTempSync('ftb_quote');
    addTearDown(() {
      try {
        tmp.deleteSync(recursive: true);
      } catch (_) {}
    });
    final path = '${tmp.path}${Platform.pathSeparator}q.snbt';
    final original = 'title: "Say hello"';
    File(path).writeAsStringSync(original);
    final spans = extractFtbSpans(original);
    spans.single.translation = '说"你好"';
    await applyFtbTranslations([
      FtbQuestFile(path: path, original: original, spans: spans),
    ]);
    final written = File(path).readAsStringSync();
    expect(written, isNot(contains('Say hello')));
    expect(written, contains(r'说\"你好\"'));
  });
}
