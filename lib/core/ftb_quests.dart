/// FTB Quests / Better Quests 任务文本翻译。
///
/// 与 hardcoded_scan 的区别：这里处理的是**实例目录**里的独立 SNBT 文件
/// （config/ftbquests/quests/*.snbt），不是 jar 内条目。任务文本集中在
/// title / description / subtitle 等键，翻译后按字符区间倒序写回原文，
/// 写回前将原文件备份为 .bak，避免误操作丢档。
library;

import 'dart:convert';
import 'dart:io';

import 'translatable_text.dart' show looksLikeDisplayText;
import 'placeholders.dart' show hasCjk;

/// FTB Quests 可翻译键（SNBT 里的显示文本字段）。
/// 与 hardcoded_scan._snbtKeys 对齐，另补 FTB Quests 常用的 name/desc 变体。
const List<String> kFtbQuestKeys = [
  'title',
  'description',
  'subtitle',
  'text',
  'message',
  'quest_name',
  'chapter_name',
  'quest_description',
  'desc',
];

final String _keyPattern = kFtbQuestKeys.map(RegExp.escape).join('|');

/// 单值：`title: "Some Quest"`
final RegExp _scalarRe = RegExp(
  '("?$_keyPattern"?)\\s*:\\s*"((?:[^"\\\\]|\\\\.)*)"',
);

/// 数组：`description: [ "Line one", "Line two" ]`
final RegExp _arrayRe = RegExp(
  '("?$_keyPattern"?)\\s*:\\s*\\[([^\\]]*)\\]',
  dotAll: true,
);

/// 数组内字符串字面量。
final RegExp _stringRe = RegExp(r'"((?:[^"\\]|\\.)*)"');

/// 一条待译文本及其在原文件中的字符区间。
class FtbTextSpan {
  final int start;
  final int end;
  final String source;
  final String field;
  String translation;

  FtbTextSpan({
    required this.start,
    required this.end,
    required this.source,
    required this.field,
    this.translation = '',
  });

  Map<String, dynamic> toJson() => {
        'start': start,
        'end': end,
        'source': source,
        'field': field,
        'translation': translation,
      };
}

/// 一个 SNBT 文件的解析结果。
class FtbQuestFile {
  final String path;
  final String original;
  final List<FtbTextSpan> spans;

  FtbQuestFile({
    required this.path,
    required this.original,
    required this.spans,
  });

  String get name => path.split(Platform.pathSeparator).last;

  /// 尚未翻译（译文为空）的源文本 → key 用 "start" 保证唯一。
  Map<String, String> get pending => {
        for (final s in spans)
          if (s.translation.isEmpty) '${s.start}': s.source,
      };

  Map<String, dynamic> toJson() => {
        'path': path,
        'spans': [for (final s in spans) s.toJson()],
      };
}

/// 扫描实例目录下的 FTB Quests SNBT 文件，提取可翻译文本。
/// 常见目录：config/ftbquests/quests/（标准）与 config/ftbquests/normal/（FTBI）。
FtbQuestScanResult scanFtbQuests(String instanceDir) {
  final files = <FtbQuestFile>[];
  final roots = <String>[
    '$instanceDir${Platform.pathSeparator}config${Platform.pathSeparator}ftbquests${Platform.pathSeparator}quests',
    '$instanceDir${Platform.pathSeparator}config${Platform.pathSeparator}ftbquests${Platform.pathSeparator}normal',
  ];
  for (final root in roots) {
    final dir = Directory(root);
    if (!dir.existsSync()) continue;
    for (final f in dir.listSync(recursive: true).whereType<File>()) {
      if (!f.path.toLowerCase().endsWith('.snbt')) continue;
      try {
        final text = utf8.decode(f.readAsBytesSync());
        final spans = extractFtbSpans(text);
        if (spans.isEmpty) continue;
        files.add(FtbQuestFile(
          path: f.path,
          original: text,
          spans: spans,
        ));
      } catch (_) {
        // 单个文件解析失败不影响整批。
      }
    }
  }
  return FtbQuestScanResult(files: files);
}

class FtbQuestScanResult {
  final List<FtbQuestFile> files;
  const FtbQuestScanResult({this.files = const []});

  int get totalTexts =>
      files.fold(0, (sum, f) => sum + f.spans.length);
  int get pendingTexts =>
      files.fold(0, (sum, f) => sum + f.pending.length);
}

/// 纯函数：从 SNBT 文本提取 (start, end, source, field) 列表。
/// 按位置排序；重叠区间只保留先出现的（数组匹配与单值匹配可能重叠）。
List<FtbTextSpan> extractFtbSpans(String text) {
  final spans = <FtbTextSpan>[];
  for (final m in _scalarRe.allMatches(text)) {
    final value = m.group(2);
    if (value == null || !looksLikeDisplayText(value) || hasCjk(value)) continue;
    // Match.start 在本机 Dart 是 getter（整段起点），用 indexOf 在整段内定位字面量。
    final s = text.indexOf('"$value"', m.start);
    if (s < 0) continue;
    spans.add(FtbTextSpan(
      start: s + 1,
      end: s + 1 + value.length,
      source: value,
      field: m.group(1) ?? 'snbt',
    ));
  }
  for (final m in _arrayRe.allMatches(text)) {
    final key = m.group(1) ?? 'snbt';
    final body = m.group(2);
    if (body == null) continue;
    final whole = m.group(0);
    if (whole == null) continue;
    final bracket = whole.indexOf('[');
    if (bracket < 0) continue;
    final bodyStart = m.start + bracket + 1;
    for (final sm in _stringRe.allMatches(body)) {
      final value = sm.group(1);
      if (value == null || !looksLikeDisplayText(value) || hasCjk(value)) continue;
      // 在原文的 [bodyStart, 整段结尾) 范围内定位该字符串字面量。
      final from = text.indexOf('"$value"', bodyStart);
      if (from < 0 || from > m.start + whole.length) continue;
      spans.add(FtbTextSpan(
        start: from + 1,
        end: from + 1 + value.length,
        source: value,
        field: key,
      ));
    }
  }
  spans.sort((a, b) => a.start.compareTo(b.start));
  // 去重叠：数组与单值正则可能都匹配到同一段，保留先出现（位置更小）者。
  final unique = <FtbTextSpan>[];
  for (final s in spans) {
    if (unique.isNotEmpty && s.start < unique.last.end) continue;
    unique.add(s);
  }
  return unique;
}

class FtbApplyResult {
  final int filesWritten;
  final int textsWritten;
  final List<String> backups;
  final List<String> warnings;

  const FtbApplyResult({
    this.filesWritten = 0,
    this.textsWritten = 0,
    this.backups = const [],
    this.warnings = const [],
  });
}

/// 把译文写回 SNBT 文件：倒序替换字符区间，避免前面的替换改变后面的偏移。
/// 每个文件写回前把原文另存同目录 `xxx.snbt.disabled`（已存在则复用首个备份，
/// 不重复覆盖，与 jar 翻译/PCL 口径一致），译文为空的条目跳过。
Future<FtbApplyResult> applyFtbTranslations(List<FtbQuestFile> files) async {
  var filesWritten = 0;
  var textsWritten = 0;
  final backups = <String>[];
  final warnings = <String>[];

  for (final file in files) {
    final done = file.spans.where((s) => s.translation.isNotEmpty).toList();
    if (done.isEmpty) continue;
    // 倒序替换：从后往前，前面的 start/end 不受影响。
    var result = file.original;
    final sorted = [...done]..sort((a, b) => b.start.compareTo(a.start));
    for (final s in sorted) {
      if (s.start < 0 || s.end > result.length || s.start > s.end) continue;
      final safe = s.translation.replaceAll('"', r'\"');
      result = result.replaceRange(s.start, s.end, safe);
      textsWritten++;
    }
    try {
      final f = File(file.path);
      // 备份：file.snbt → file.snbt.disabled（与 jar 翻译一致，已存在不覆盖）。
      final bakPath = '${file.path}.disabled';
      if (!File(bakPath).existsSync()) {
        await f.copy(bakPath);
      }
      backups.add(bakPath);
      await f.writeAsString(result);
      filesWritten++;
    } catch (e) {
      warnings.add('${file.name} 写回失败：$e');
    }
  }

  return FtbApplyResult(
    filesWritten: filesWritten,
    textsWritten: textsWritten,
    backups: backups,
    warnings: warnings,
  );
}
