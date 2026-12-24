/// 词库词条治理：分类 / 归一化 / 质量评分 / 相同词条合并 / 自检 / 排序。
///
/// 纯 Dart（只依赖内置词库表），与 Flutter 解耦以便单测。
/// 这里的所有函数都不直接读写磁盘，由 UI 层决定何时落盘。
library;

import 'builtin_glossary.dart';
import 'cfpa_builtin_glossary.dart';
import 'delta_builtin_glossary.dart';
import 'i18ndict_builtin_glossary.dart';
import 'mc1710_builtin_glossary.dart';
import 'mixed_lang.dart';
import 'placeholders.dart' show formatSpecs;

/// 词条类型。
/// - [word] 单词：不含空白的单个术语（Diamond / copper_ingot / Netherite）
/// - [phrase] 短语：含空白的多词组合（Netherite Ingot / "Cannot be placed"）
///
/// 下划线/连字符视为单词内部字符（与模糊替换的词边界规则一致：
/// [a-zA-Z0-9_] 相邻才算同一词），所以 `copper_ingot` 仍归为单词。
enum GlossaryTermType { word, phrase }

String termTypeLabel(GlossaryTermType t) =>
    t == GlossaryTermType.word ? '单词' : '短语';

final RegExp _ws = RegExp(r'\s+');

/// 仅匹配格式指示符本身，用于「剥掉占位符后还剩什么」的判断。
final RegExp _specOnly = RegExp(r'%[0-9]+\$[sd]?|%[-+ 0-9.,]*[sdf]|%%');

/// 这条「纯英文」译文像不像**一整句没译的散文**？
///
/// 词库里把词条译成英文往往是**故意的**：单位（`mB` / `FE` / `RPM`）、
/// 缩写（`ALT` / `FPS` / `JEI`）、音符名（`;A;B;C`）、命令语法
/// （`/projecte setEMC ...`）、专名（`Magnum Star Zwei`）。这些没有中文是对的。
///
/// 实测在 38,137 条真实词库里，用「不含汉字」一刀切会报 198 条，
/// 逐条看过 **198 条全是这种合法保留**——真正的「整句没译」是 0 条。
/// 判据改成「像散文」后才不会有噪音：排除代码形态、至少 3 个英文词、
/// 且含小写开头的实词（专名是 Title Case，行文才有小写词）。
bool _looksUntranslatedProse(String s) {
  final t = s.trim();
  if (t.isEmpty) return false;
  if (t.startsWith('/')) return false;
  for (final c in const ['[', ']', '<', '>', '=', ':', ';', '{', '}', '_']) {
    if (t.contains(c)) return false;
  }
  // `a,b,c` 这种逗号列表（中间无空格）是指令参数，不是句子
  if (t.contains(',') && !t.contains(' ')) return false;
  final words = t
      .replaceAll(_specOnly, ' ')
      .split(RegExp(r'[^A-Za-z]+'))
      .where((w) => w.isNotEmpty)
      .toList();
  if (words.length < 3) return false;
  for (final w in words) {
    if (w.length < 4) continue;
    final c0 = w[0];
    if (c0.toLowerCase() == c0 && c0.toUpperCase() != c0) return true;
  }
  return false;
}
final RegExp _cjk = RegExp(r'[\u4e00-\u9fff]');
final RegExp _asciiWord = RegExp(r'[A-Za-z]{3,}');
final RegExp _control = RegExp(r'[\x00-\x08\x0B\x0C\x0E-\x1F\x7F]');

/// ASCII 空白（与 Dart RegExp `\s` 在 ASCII 范围内的定义一致）。
bool _isAsciiWhitespace(int c) =>
    c == 0x20 || (c >= 0x09 && c <= 0x0D);

/// 纯 ASCII 字符串去掉首尾空白后的 [start, end) 区间。
/// 含非 ASCII 时返回 null —— 此时 Unicode 空白的语义以 RegExp/trim 为准，
/// 调用方回退到原来的正则实现，保证行为完全一致。
(int, int)? _asciiTrimBounds(String s) {
  var start = 0;
  var end = s.length;
  while (start < end) {
    final c = s.codeUnitAt(start);
    if (c >= 0x80) return null;
    if (!_isAsciiWhitespace(c)) break;
    start++;
  }
  while (end > start) {
    final c = s.codeUnitAt(end - 1);
    if (c >= 0x80) return null;
    if (!_isAsciiWhitespace(c)) break;
    end--;
  }
  for (var i = start; i < end; i++) {
    if (s.codeUnitAt(i) >= 0x80) return null;
  }
  return (start, end);
}

/// 词条类型：不含（非首尾）空白为单词，否则为短语。
///
/// 词库绝大多数键是纯 ASCII，原先每条约一次 `trim()` + 正则 `hasMatch`，
/// 3.9 万条统计实测 174ms；这里走逐字符扫描的快路径，非 ASCII 才回退正则。
GlossaryTermType termTypeOf(String en) {
  final bounds = _asciiTrimBounds(en);
  if (bounds == null) {
    return _ws.hasMatch(en.trim()) ? GlossaryTermType.phrase : GlossaryTermType.word;
  }
  final (start, end) = bounds;
  for (var i = start; i < end; i++) {
    if (_isAsciiWhitespace(en.codeUnitAt(i))) return GlossaryTermType.phrase;
  }
  return GlossaryTermType.word;
}

/// 归一化比较键：trim + 折叠连续空白 + 转小写。
/// `Diamond` / ` diamond ` / `DIAMOND` 视为同一词条。
String normalizeTermKey(String en) {
  final bounds = _asciiTrimBounds(en);
  if (bounds == null) return en.trim().replaceAll(_ws, ' ').toLowerCase();
  final (start, end) = bounds;
  var needsFold = false;
  var prevWs = false;
  for (var i = start; i < end; i++) {
    final c = en.codeUnitAt(i);
    final isWs = _isAsciiWhitespace(c);
    // 只有「非普通空格的空白」或「连续空白」才真正需要正则折叠。
    if (isWs && (c != 0x20 || prevWs)) {
      needsFold = true;
      break;
    }
    prevWs = isWs;
  }
  final s = start == 0 && end == en.length ? en : en.substring(start, end);
  return needsFold ? s.replaceAll(_ws, ' ').toLowerCase() : s.toLowerCase();
}

/// 规范书写形式：trim + 折叠连续空白（保留大小写）。
String canonicalTermKey(String en) {
  final bounds = _asciiTrimBounds(en);
  if (bounds == null) return en.trim().replaceAll(_ws, ' ');
  final (start, end) = bounds;
  var needsFold = false;
  var prevWs = false;
  for (var i = start; i < end; i++) {
    final c = en.codeUnitAt(i);
    final isWs = _isAsciiWhitespace(c);
    if (isWs && (c != 0x20 || prevWs)) {
      needsFold = true;
      break;
    }
    prevWs = isWs;
  }
  final s = start == 0 && end == en.length ? en : en.substring(start, end);
  return needsFold ? s.replaceAll(_ws, ' ') : s;
}

/// 译文质量评分（越大越好），用于相同词条合并时挑选保留哪条译文。
/// 纯中文 > 含中文但残留英文 > 无中文（等于没翻译）；同档下更简洁优先。
int translationQuality(String zh) {
  final s = zh.trim();
  if (s.isEmpty) return -1000;
  var score = _cjk.hasMatch(s) ? 100 : -100;
  score -= _asciiWord.allMatches(s).length * 12;
  score += s.length <= 60 ? 10 : -30;
  if (_control.hasMatch(s)) score -= 30;
  score -= s.length ~/ 8;
  return score;
}

/// 键的保留优先级（数字越小越优先）：
/// 1) 与内置词库完全一致的写法（避免精确匹配失效）
/// 2) 首字母大写的写法（更像人工维护的术语）
/// 3) 其它
int _keyRank(String key) {
  if (builtinGlossary.containsKey(key)) return 0;
  if (cfpaBuiltinGlossary.containsKey(key)) return 0;
  if (mc1710BuiltinGlossary.containsKey(key)) return 0;
  if (i18ndictBuiltinGlossary.containsKey(key)) return 0;
  if (deltaBuiltinGlossary.containsKey(key)) return 0;
  final c = canonicalTermKey(key);
  if (c.isNotEmpty && c[0].toUpperCase() == c[0] && c[0].toLowerCase() != c[0]) {
    return 1;
  }
  return 2;
}

// ---------------------------------------------------------------- 统计

class GlossaryStats {
  final int total;
  final int words;
  final int phrases;
  final int duplicateGroups;
  final int duplicateExtra;

  const GlossaryStats({
    required this.total,
    required this.words,
    required this.phrases,
    required this.duplicateGroups,
    required this.duplicateExtra,
  });
}

GlossaryStats analyzeGlossary(Map<String, String> glossary) {
  var words = 0, phrases = 0;
  final groups = <String, int>{};
  for (final k in glossary.keys) {
    if (termTypeOf(k) == GlossaryTermType.word) {
      words++;
    } else {
      phrases++;
    }
    final n = normalizeTermKey(k);
    groups[n] = (groups[n] ?? 0) + 1;
  }
  var dupGroups = 0, dupExtra = 0;
  for (final c in groups.values) {
    if (c > 1) {
      dupGroups++;
      dupExtra += c - 1;
    }
  }
  return GlossaryStats(
    total: glossary.length,
    words: words,
    phrases: phrases,
    duplicateGroups: dupGroups,
    duplicateExtra: dupExtra,
  );
}

// ---------------------------------------------------------------- 相同词条合并

class GlossaryMergeResult {
  /// 合并后的词库（新 Map，不修改入参）。
  final Map<String, String> glossary;

  /// 被合并掉的原始键（这些键不再单独存在）。
  final List<String> removedKeys;

  /// 保留键 -> 最终译文（可能来自被合并掉的某条）。
  final Map<String, String> keptTranslation;

  const GlossaryMergeResult(
    this.glossary,
    this.removedKeys,
    this.keptTranslation,
  );

  int get mergedCount => removedKeys.length;
}

/// 把归一化后相同的词条合并成一条，保留质量最高的译文。
///
/// 「相同」= 忽略大小写 + 忽略首尾空格 + 折叠内部连续空白。
/// 保留的键按 [_keyRank] 挑选；空键会被丢弃。
GlossaryMergeResult mergeDuplicateTerms(Map<String, String> glossary) {
  final groups = <String, List<String>>{};
  for (final k in glossary.keys) {
    if (k.trim().isEmpty) continue;
    (groups[normalizeTermKey(k)] ??= <String>[]).add(k);
  }
  final out = <String, String>{};
  final removed = <String>[];
  final kept = <String, String>{};
  groups.forEach((_, keys) {
    if (keys.length == 1) {
      out[keys.first] = glossary[keys.first]!;
      return;
    }
    final sorted = List<String>.from(keys)
      ..sort((a, b) {
        final r = _keyRank(a).compareTo(_keyRank(b));
        return r != 0 ? r : a.compareTo(b);
      });
    final winner = sorted.first;
    var bestZh = glossary[winner]!;
    var bestScore = translationQuality(bestZh);
    for (final k in sorted.skip(1)) {
      final zh = glossary[k]!;
      final score = translationQuality(zh);
      if (score > bestScore) {
        bestScore = score;
        bestZh = zh;
      }
      removed.add(k);
    }
    final finalZh = bestZh.trim();
    out[winner] = finalZh;
    kept[winner] = finalZh;
  });
  return GlossaryMergeResult(out, removed, kept);
}

// ---------------------------------------------------------------- 主动写入（新增/导入）

class TermUpsertResult {
  /// 实际写入的键（可能与输入大小写/空格不同——发生了合并）。
  final String key;

  /// 被覆盖的旧译文；null 表示这是全新词条。
  final String? previous;

  /// 输入写法与实际保留写法是否不同。
  final bool renamed;

  const TermUpsertResult(this.key, this.previous, this.renamed);

  bool get isOverwrite => previous != null;
}

/// 建一次归一化索引，供批量写入 O(1) 查找，避免 O(n²)。
Map<String, String> buildTermIndex(Map<String, String> glossary) {
  final idx = <String, String>{};
  for (final k in glossary.keys) {
    final n = normalizeTermKey(k);
    if (n.isEmpty) continue;
    idx.putIfAbsent(n, () => k);
  }
  return idx;
}

/// 主动写入一条词条：若词库里已有「相同词条」，直接合并覆盖到那条上，
/// 不再产生重复键。这是「有相同词条时自动合并覆盖」的单一入口。
TermUpsertResult upsertTerm(
  Map<String, String> glossary,
  Map<String, String> index,
  String en,
  String zh,
) {
  final canon = canonicalTermKey(en);
  final norm = normalizeTermKey(en);
  final value = zh.trim();
  final existing = index[norm];
  if (existing != null) {
    final prev = glossary[existing];
    glossary[existing] = value;
    return TermUpsertResult(existing, prev, existing != canon);
  }
  glossary[canon] = value;
  index[norm] = canon;
  return TermUpsertResult(canon, null, false);
}

class BulkUpsertResult {
  final int added;
  final int overwritten;
  final int mergedWritings; // 输入写法与已有键不同、被合并的条数
  const BulkUpsertResult(this.added, this.overwritten, this.mergedWritings);
}

/// 批量写入（导入 / 回填用）：内部只建一次索引；调用方已有索引（例如
/// [AppConfig.beginGlossaryEdit] 返回的增量缓存索引）时可通过 [index] 传入，
/// 避免在大词库上重复 O(n) 建索引。
/// 语义是「用新译文覆盖相同词条」——仅用于用户主动导入/新增；
/// 翻译自动回填请走 [AppConfig.mergeBackGlossary]，那里不会覆盖已有词条。
BulkUpsertResult upsertTerms(
  Map<String, String> glossary,
  Map<String, String> incoming, {
  Map<String, String>? index,
}) {
  final idx = index ?? buildTermIndex(glossary);
  var added = 0, overwritten = 0, renamed = 0;
  incoming.forEach((en, zh) {
    if (en.trim().isEmpty || zh.trim().isEmpty) return;
    final r = upsertTerm(glossary, idx, en, zh);
    if (r.isOverwrite) {
      overwritten++;
    } else {
      added++;
    }
    if (r.renamed) renamed++;
  });
  return BulkUpsertResult(added, overwritten, renamed);
}

/// 查找归一化后相同的已有键；找不到返回 null。
String? findEquivalentKey(Map<String, String> glossary, String en) {
  final norm = normalizeTermKey(en);
  for (final k in glossary.keys) {
    if (normalizeTermKey(k) == norm) return k;
  }
  return null;
}

// ---------------------------------------------------------------- 自检

enum GlossaryIssueKind {
  emptyKey,
  emptyValue,
  untrimmed,
  duplicate,
  noCjk,
  residualEnglish,
  tooLong,
  placeholder,
  controlChar,
  sameTranslation,
}

extension GlossaryIssueKindX on GlossaryIssueKind {
  String get label => switch (this) {
        GlossaryIssueKind.emptyKey => '空词条名',
        GlossaryIssueKind.emptyValue => '空译文',
        GlossaryIssueKind.untrimmed => '首尾空格',
        GlossaryIssueKind.duplicate => '相同词条',
        GlossaryIssueKind.noCjk => '译文无中文',
        GlossaryIssueKind.residualEnglish => '译文残留英文',
        GlossaryIssueKind.tooLong => '译文过长',
        GlossaryIssueKind.placeholder => '疑似占位符',
        GlossaryIssueKind.controlChar => '控制字符',
        GlossaryIssueKind.sameTranslation => '多键共用译文',
      };

  bool get autoFixable => switch (this) {
        GlossaryIssueKind.emptyKey ||
        GlossaryIssueKind.emptyValue ||
        GlossaryIssueKind.untrimmed ||
        GlossaryIssueKind.duplicate ||
        GlossaryIssueKind.controlChar => true,
        _ => false,
      };

  String get advice => switch (this) {
        GlossaryIssueKind.duplicate => '一键修复会合并为一条，保留质量最高的译文',
        GlossaryIssueKind.residualEnglish => '建议人工校对，或到「替换译词」批量修正',
        GlossaryIssueKind.noCjk => '说明该条尚未真正翻译，建议人工补译',
        GlossaryIssueKind.tooLong => '译文比原文还长，多为重复或拼接异常，建议核对',
        GlossaryIssueKind.placeholder => '译文格式符与原文不一致，代入后可能缺参崩溃',
        GlossaryIssueKind.sameTranslation => '多为正常的一词多译，仅作提示',
        _ => '一键修复可自动处理',
      };
}

class GlossaryIssue {
  final GlossaryIssueKind kind;
  final String key;
  final String detail;
  const GlossaryIssue(this.kind, this.key, this.detail);

  bool get autoFixable => kind.autoFixable;
  String get label => kind.label;
}

class GlossaryAuditReport {
  final GlossaryStats stats;
  final List<GlossaryIssue> issues;

  /// 各类问题的**总数**（issues 明细有上限，这里给全量）。
  final Map<GlossaryIssueKind, int> counts;

  const GlossaryAuditReport(this.stats, this.issues, this.counts);

  int get totalIssues => counts.values.fold(0, (a, b) => a + b);

  int get fixableCount => counts.entries
      .where((e) => e.key.autoFixable)
      .fold(0, (sum, e) => sum + e.value);

  /// 生成可复制的纯文本报告。
  String toText() {
    final buf = StringBuffer()
      ..writeln('词库自检报告')
      ..writeln('总词条 ${stats.total} 条：单词 ${stats.words} / 短语 ${stats.phrases}')
      ..writeln('相同词条 ${stats.duplicateGroups} 组（可合并 ${stats.duplicateExtra} 条）')
      ..writeln('问题合计 $totalIssues 项，其中可自动修复 $fixableCount 项');
    for (final kind in GlossaryIssueKind.values) {
      final n = counts[kind] ?? 0;
      if (n > 0) {
        buf.writeln('· ${kind.label}：$n 项${kind.autoFixable ? '（可自动修复）' : ''}'
            ' — ${kind.advice}');
      }
    }
    if (issues.isNotEmpty) {
      buf.writeln('');
      buf.writeln('明细（最多列出 ${issues.length} 项）：');
      for (final i in issues) {
        buf.writeln('[${i.label}] ${i.key.isEmpty ? '(空键)' : i.key} — ${i.detail}');
      }
    }
    return buf.toString();
  }
}

/// 词库自检：只读，不修改入参。明细每类最多 [_maxDetailPerKind] 条，
/// 但 [GlossaryAuditReport.counts] 给出全量计数，避免大词库刷屏。
const int _maxDetailPerKind = 12;

GlossaryAuditReport auditGlossary(Map<String, String> glossary) {
  final base = analyzeGlossary(glossary);
  final counts = <GlossaryIssueKind, int>{};
  final perKind = <GlossaryIssueKind, int>{};
  final issues = <GlossaryIssue>[];

  void report(GlossaryIssueKind kind, String key, String detail) {
    counts[kind] = (counts[kind] ?? 0) + 1;
    final seen = perKind[kind] ?? 0;
    perKind[kind] = seen + 1;
    if (seen < _maxDetailPerKind) {
      issues.add(GlossaryIssue(kind, key, detail));
    }
  }

  // 相同词条分组
  final groups = <String, List<String>>{};
  for (final k in glossary.keys) {
    if (k.trim().isEmpty) continue;
    (groups[normalizeTermKey(k)] ??= <String>[]).add(k);
  }
  groups.forEach((norm, keys) {
    if (keys.length > 1) {
      report(GlossaryIssueKind.duplicate, norm,
          '${keys.length} 条写法指向同一词条：${keys.take(6).join(' / ')}');
    }
  });

  // 多键共用译文（仅短译文，避免通用词刷屏）
  final byZh = <String, List<String>>{};
  glossary.forEach((en, zh) {
    final z = zh.trim();
    if (z.isNotEmpty && z.length <= 20) {
      (byZh[z] ??= <String>[]).add(en);
    }
  });
  byZh.forEach((zh, keys) {
    if (keys.length > 1) {
      report(GlossaryIssueKind.sameTranslation, zh,
          '${keys.length} 个词条共用此译文：${keys.take(4).join(' / ')}');
    }
  });

  glossary.forEach((en, zh) {
    final label = en.isEmpty ? '(空键)' : en;
    if (en.trim().isEmpty) {
      report(GlossaryIssueKind.emptyKey, '', '译文中：$zh');
    }
    if (zh.trim().isEmpty) {
      report(GlossaryIssueKind.emptyValue, label, '该词条没有译文');
    }
    if (en != canonicalTermKey(en) || zh != zh.trim()) {
      report(GlossaryIssueKind.untrimmed, label,
          '键或译文含首尾空格 / 连续空白');
    }
    final z = zh.trim();
    if (z.isNotEmpty) {
      if (!_cjk.hasMatch(z)) {
        // 只报「像整句没译」的，不报单位/缩写/命令语法/专名。见 _looksUntranslatedProse。
        if (_looksUntranslatedProse(z)) {
          report(GlossaryIssueKind.noCjk, label, '译文：$z');
        }
      } else {
        // 只报「中文里夹着成句英文」的半翻，不再用「出现任意 3 字母英文词」。
        // 后者在 38,137 条词库里会报 1,588 条，其中真错约 5 条（信噪比 1:318），
        // 结果是这一项彻底失去可用性——噪音把真问题埋掉了。
        final residual = findResidualEnglish(en, z);
        if (residual.isNotEmpty) {
          report(GlossaryIssueKind.residualEnglish, label,
              '译文：$z｜残留：${residual.join(' / ')}');
        }
      }
      // 「过长」不该用绝对字数：中文译文正常就该有几十字。
      // 实测 37,939 条含中文译文里 **没有任何一条比原文长**，
      // 绝对阈值 60 字只在报正常长句（88 条，全是误报）。
      // 改成相对判据后归零，只在「译文比原文还长」——
      // 重复、拼接异常这类真故障——时才发声。
      if (z.length > 60 && z.length > en.length) {
        report(GlossaryIssueKind.tooLong, label,
            '译文 ${z.length} 字，比原文的 ${en.length} 字还长');
      }
      // 格式符必须与原文一致。旧实现只要「含格式符」就提示一声，
      // 于是「key 被截断成句子残片、译文却带 %d」这类条目查不出来——
      // 它们参与子短语替换时会把 %d 注入无实参的句子，游戏内直接抛异常。
      // 这里只比 %/{ } 形式，§ 颜色码不算：中文译文补 §r 复位是常规做法。
      final srcSpecs = <String, int>{};
      for (final t in formatSpecs(en)) {
        srcSpecs[t] = (srcSpecs[t] ?? 0) + 1;
      }
      final extraSpecs = <String>[];
      for (final t in formatSpecs(z)) {
        final left = srcSpecs[t] ?? 0;
        if (left <= 0) {
          extraSpecs.add(t);
        } else {
          srcSpecs[t] = left - 1;
        }
      }
      final missingSpecs = [
        for (final e in srcSpecs.entries)
          if (e.value > 0) '${e.key}×${e.value}',
      ];
      if (extraSpecs.isNotEmpty || missingSpecs.isNotEmpty) {
        report(
          GlossaryIssueKind.placeholder,
          label,
          '格式符与原文不一致'
          '${extraSpecs.isNotEmpty ? '｜多出 ${extraSpecs.join(', ')}' : ''}'
          '${missingSpecs.isNotEmpty ? '｜缺少 ${missingSpecs.join(', ')}' : ''}',
        );
      }
      if (_control.hasMatch(z) || _control.hasMatch(en)) {
        report(GlossaryIssueKind.controlChar, label, '含不可见控制字符');
      }
    }
  });

  return GlossaryAuditReport(base, issues, counts);
}

class GlossaryFixResult {
  final Map<String, String> glossary;
  final int removed;
  final int trimmed;
  final int cleaned;
  final int merged;
  const GlossaryFixResult(
    this.glossary,
    this.removed,
    this.trimmed,
    this.cleaned,
    this.merged,
  );

  String get summary => '删除空项 $removed · 整理空格 $trimmed · '
      '清除控制字符 $cleaned · 合并相同词条 $merged';
}

/// 一键修复：只处理能安全自动化的四类问题，不改动译文内容本身
/// （残留英文 / 过长 / 占位符 / 无中文 一律只报告，交人工判断）。
GlossaryFixResult autoFixGlossary(Map<String, String> glossary) {
  var removed = 0, trimmed = 0, cleaned = 0, collapsed = 0;
  final stage = <String, String>{};
  glossary.forEach((en, zh) {
    if (en.trim().isEmpty || zh.trim().isEmpty) {
      removed++;
      return;
    }
    final key = canonicalTermKey(en);
    var value = zh.trim();
    if (_control.hasMatch(value) || _control.hasMatch(key)) {
      value = value.replaceAll(_control, '');
      cleaned++;
    }
    if (key != en || value != zh) trimmed++;
    value = value.trim();
    if (value.isEmpty) {
      removed++;
      return;
    }
    if (stage.containsKey(key)) {
      // trim 后完全同键：保留质量更高的译文
      collapsed++;
      if (translationQuality(value) > translationQuality(stage[key]!)) {
        stage[key] = value;
      }
    } else {
      stage[key] = value;
    }
  });
  // 归一化相同（大小写/空白变体）交给合并器，按质量挑译文、按优先级挑键。
  final merged = mergeDuplicateTerms(stage);
  return GlossaryFixResult(
    merged.glossary,
    removed,
    trimmed,
    cleaned,
    collapsed + merged.mergedCount,
  );
}

// ---------------------------------------------------------------- 排序

enum GlossarySort {
  enAsc,
  enDesc,
  zhAsc,
  zhDesc,
  lengthDesc,
  lengthAsc,
  phraseFirst,
  wordFirst,
}

String glossarySortLabel(GlossarySort s) => switch (s) {
      GlossarySort.enAsc => '英文 A→Z',
      GlossarySort.enDesc => '英文 Z→A',
      GlossarySort.zhAsc => '中文译文 ↑',
      GlossarySort.zhDesc => '中文译文 ↓',
      GlossarySort.lengthDesc => '词条长度 长→短',
      GlossarySort.lengthAsc => '词条长度 短→长',
      GlossarySort.phraseFirst => '短语优先',
      GlossarySort.wordFirst => '单词优先',
    };

int _cmpEn(String a, String b) => a.toLowerCase().compareTo(b.toLowerCase());

/// 排序比较器（纯字符串入参，大列表排序时零临时对象分配）。
/// 只影响显示，不改变词库文件的落盘顺序。
int compareTerms(
  String aEn,
  String aZh,
  String bEn,
  String bZh,
  GlossarySort sort,
) {
  int byEn() => _cmpEn(aEn, bEn);
  return switch (sort) {
    GlossarySort.enAsc => byEn(),
    GlossarySort.enDesc => -byEn(),
    GlossarySort.zhAsc => aZh.compareTo(bZh) != 0 ? aZh.compareTo(bZh) : byEn(),
    GlossarySort.zhDesc => aZh.compareTo(bZh) != 0 ? bZh.compareTo(aZh) : byEn(),
    GlossarySort.lengthDesc => aEn.length != bEn.length
        ? bEn.length.compareTo(aEn.length)
        : byEn(),
    GlossarySort.lengthAsc => aEn.length != bEn.length
        ? aEn.length.compareTo(bEn.length)
        : byEn(),
    GlossarySort.phraseFirst => _typeCmp(
        aEn, bEn, GlossaryTermType.phrase, byEn),
    GlossarySort.wordFirst => _typeCmp(aEn, bEn, GlossaryTermType.word, byEn),
  };
}

int _typeCmp(
  String aEn,
  String bEn,
  GlossaryTermType first,
  int Function() byEn,
) {
  final ta = termTypeOf(aEn) == first ? 0 : 1;
  final tb = termTypeOf(bEn) == first ? 0 : 1;
  return ta != tb ? ta.compareTo(tb) : byEn();
}

/// 便捷：对词条列表按指定方式排序（返回新列表）。
List<MapEntry<String, String>> sortGlossaryEntries(
  Iterable<MapEntry<String, String>> entries,
  GlossarySort sort,
) {
  final list = entries.toList()
    ..sort((a, b) => compareTerms(a.key, a.value, b.key, b.value, sort));
  return list;
}
