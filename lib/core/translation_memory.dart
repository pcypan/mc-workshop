/// 翻译记忆库（Translation Memory，借鉴 Crowdin TM）。
///
/// 与 [TranslateCache] 的区别：缓存只做「源文本精确命中」，本模块在此之上
/// 增加**相似度模糊匹配**——模组升级后文案微调（多一个空格、改个标点、
/// 换个人称）时仍能复用历史译文，省请求、提术语一致性。
///
/// 纯 Dart，无 Flutter 依赖，可单测。占位符签名不一致的两个源文本永不匹配，
/// 避免把 `%s` 的译文套到 `%d` 上导致运行时缺参。
library;

import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'placeholders.dart' show placeholderRe;

/// 一条模糊命中结果。
class TmMatch {
  final String source;
  final String translation;
  final double score;

  const TmMatch({
    required this.source,
    required this.translation,
    required this.score,
  });
}

/// 默认模糊命中阈值。0.88 意味着只有高度相似的文案才复用，
/// 宁可多翻一条，也不要把「你获得了 %d 个」误套到「你失去了 %d 个」。
const double kTmDefaultThreshold = 0.88;

/// 首尾标点集合（Dart RegExp 不支持 \p{Punct}，用显式字符集替代）。
final RegExp _edgePunct = RegExp(r'''^[\s.,!?;:'"()\[\]{}<>~_\-/\\]+|[\s.,!?;:'"()\[\]{}<>~_\-/\\]+$''');

/// 归一化：小写、折叠空白、去掉首尾标点，保留占位符原样。
String normalizeTmText(String text) {
  var s = text.trim().toLowerCase();
  s = s.replaceAll(RegExp(r'\s+'), ' ');
  s = s.replaceAll(_edgePunct, '');
  return s;
}

/// 占位符签名：按出现顺序归一化类型（%1\$s → %s），用于拦截跨类型误匹配。
String _placeholderSignature(String text) {
  return placeholderRe
      .allMatches(text)
      .map((m) => m.group(0) ?? '')
      .map((t) {
        final at = t.indexOf('\$');
        if (t.startsWith('%') && at > 0) return '%${t.substring(at + 1)}';
        return t;
      })
      .toList()
      .join('|');
}

/// 字符二元组 Dice 系数。对 MC 短词条比对整句编辑距离更稳，
/// 且对「语序微调 / 词形变化」容忍度合适。
double _bigramDice(String a, String b) {
  if (a == b) return 1.0;
  if (a.isEmpty || b.isEmpty) return 0.0;
  if (a.length < 2 || b.length < 2) {
    return a == b ? 1.0 : 0.0;
  }
  final grams = <String, int>{};
  for (var i = 0; i < a.length - 1; i++) {
    final g = a.substring(i, i + 2);
    grams[g] = (grams[g] ?? 0) + 1;
  }
  var overlap = 0;
  for (var i = 0; i < b.length - 1; i++) {
    final g = b.substring(i, i + 2);
    final n = grams[g] ?? 0;
    if (n > 0) {
      overlap++;
      grams[g] = n - 1;
    }
  }
  return 2 * overlap / (a.length + b.length - 2);
}

/// 两段文本的 TM 相似度（0~1）。占位符签名不同直接判 0。
double tmSimilarity(String a, String b) {
  if (_placeholderSignature(a) != _placeholderSignature(b)) return 0.0;
  return _bigramDice(normalizeTmText(a), normalizeTmText(b));
}

/// 预计算一段文本的二元组**多重集**（计数，不能只存 Set：原文重复字符时
/// Dice 的 overlap 受重复次数约束）。一次查询只算一次，供所有候选复用。
Map<String, int> _bigramCounts(String text) {
  final counts = <String, int>{};
  for (var i = 0; i < text.length - 1; i++) {
    final g = text.substring(i, i + 2);
    counts[g] = (counts[g] ?? 0) + 1;
  }
  return counts;
}

/// 用预计算的查询二元组计数，与候选文本求 Dice；语义与 [_bigramDice] 完全一致。
double _bigramDicePrepared(
  String normalizedA,
  Map<String, int> aCounts,
  String normalizedB,
) {
  if (normalizedA == normalizedB) return 1.0;
  if (normalizedA.isEmpty || normalizedB.isEmpty) return 0.0;
  if (normalizedA.length < 2 || normalizedB.length < 2) {
    return normalizedA == normalizedB ? 1.0 : 0.0;
  }
  final grams = Map<String, int>.from(aCounts);
  var overlap = 0;
  for (var i = 0; i < normalizedB.length - 1; i++) {
    final g = normalizedB.substring(i, i + 2);
    final n = grams[g] ?? 0;
    if (n > 0) {
      overlap++;
      grams[g] = n - 1;
    }
  }
  return 2 * overlap / (normalizedA.length + normalizedB.length - 2);
}

/// 在给定阈值下，两个长度是否**可能**达到该 Dice 分数。
/// overlap ≤ min(lenA,lenB)-1，故 2*overlap/(lenA+lenB-2) 有上界；
/// 上界低于阈值即可安全剪枝，不会漏掉原本能命中的候选。
bool _lengthCanReachThreshold(int a, int b, double threshold) {
  if (a < 2 || b < 2) return a == b;
  final maxOverlap = (a < b ? a : b) - 1;
  return 2 * maxOverlap >= threshold * (a + b - 2) - 1e-12;
}

/// 翻译记忆库：源文本 → 译文。持久化到 JSON 文件（原子写由调用方负责或使用 [save]）。
class TranslationMemory {
  final Map<String, String> _entries = {};

  /// 存盘失败回调。传 UI 的 onWarn 即可把「以为已持久化其实没写成」暴露出来。
  /// 内存态始终保留，用户仍可继续翻译并在设置页看到警告。
  final void Function(String message)? onSaveError;

  /// 最近一次存盘失败原因（成功写盘后清空）。
  String? lastSaveError;

  /// 二元组倒排索引：gram → 包含该 gram 的源文本集合。
  /// 只在第一次模糊查询时构建；entries 变更后失效重建。
  final Map<String, Set<String>> _gramIndex = {};
  bool _indexDirty = true;

  void _markIndexDirty() => _indexDirty = true;

  void _ensureIndex() {
    if (!_indexDirty) return;
    _gramIndex.clear();
    for (final key in _entries.keys) {
      final norm = normalizeTmText(key);
      for (var i = 0; i < norm.length - 1; i++) {
        final g = norm.substring(i, i + 2);
        (_gramIndex[g] ??= <String>{}).add(key);
      }
    }
    _indexDirty = false;
  }

  TranslationMemory({this.onSaveError});

  factory TranslationMemory.fromJson(
    String raw, {
    void Function(String message)? onSaveError,
  }) {
    final mem = TranslationMemory(onSaveError: onSaveError);
    try {
      final data = jsonDecode(raw);
      if (data is Map) {
        data.forEach((k, v) => mem._entries['$k'] = '$v');
      }
    } catch (_) {}
    return mem;
  }

  factory TranslationMemory.fromFile(
    String path, {
    void Function(String message)? onSaveError,
  }) {
    try {
      final file = File(path);
      if (file.existsSync()) {
        return TranslationMemory.fromJson(
          file.readAsStringSync(),
          onSaveError: onSaveError,
        );
      }
    } catch (_) {}
    return TranslationMemory(onSaveError: onSaveError);
  }

  /// 原子写：先写临时文件再 rename，避免崩溃留下半截 JSON。
  /// 返回是否成功；失败时保留内存态并记录 [lastSaveError]，同时触发 [onSaveError]。
  bool save(String path) {
    final file = File(path);
    final tmp = '$path.tmp';
    try {
      file.parent.createSync(recursive: true);
      File(tmp).writeAsStringSync(toJson());
      File(tmp).renameSync(path);
      lastSaveError = null;
      return true;
    } catch (e) {
      lastSaveError = e.toString();
      onSaveError?.call('翻译记忆保存失败（$path）：$e');
      return false;
    }
  }

  /// 后台落盘：语义与 [save] 相同（返回是否成功、失败照常回调），但 JSON
  /// 编码与写文件放在后台 isolate，不占主线程。记忆库越大收益越明显。
  Future<bool> saveAsync(String path) async {
    final snapshot = Map<String, String>.from(_entries);
    try {
      await Isolate.run(() {
        final file = File(path);
        final tmp = '$path.tmp';
        file.parent.createSync(recursive: true);
        File(tmp).writeAsStringSync(jsonEncode(snapshot));
        File(tmp).renameSync(path);
      });
      lastSaveError = null;
      return true;
    } catch (e) {
      lastSaveError = e.toString();
      onSaveError?.call('翻译记忆保存失败（$path）：$e');
      return false;
    }
  }

  int get length => _entries.length;

  bool contains(String source) => _entries.containsKey(source);

  String? exact(String source) => _entries[source];

  void remember(String source, String translation) {
    final zh = translation.trim();
    if (source.trim().isEmpty || zh.isEmpty) return;
    _entries[source] = zh;
    _markIndexDirty();
  }

  void rememberAll(Map<String, String> pairs) {
    pairs.forEach(remember);
  }

  void remove(String source) {
    if (_entries.remove(source) != null) _markIndexDirty();
  }

  void clear() {
    _entries.clear();
    _markIndexDirty();
  }

  /// 查找最佳模糊命中。精确命中得分 1.0；低于阈值返回 null。
  /// [excludeSource] 用于排除自身（校对回填时避免命中刚存的同一条）。
  TmMatch? findSimilar(
    String source, {
    double threshold = kTmDefaultThreshold,
    String? excludeSource,
  }) {
    final exactHit = _entries[source];
    if (exactHit != null) {
      return TmMatch(source: source, translation: exactHit, score: 1.0);
    }

    // 查询侧只算一次：占位符签名、归一化文本、二元组计数。
    final qSig = _placeholderSignature(source);
    final qNorm = normalizeTmText(source);
    final Map<String, int> qCounts =
        qNorm.length >= 2 ? _bigramCounts(qNorm) : const <String, int>{};

    Iterable<MapEntry<String, String>> candidates;
    if (threshold <= 0) {
      // 阈值为 0 时任何文本都命中，索引无法剪枝，退化为全表但复用预计算。
      candidates = _entries.entries;
    } else if (qNorm.length < 2) {
      // 短文本只有「归一化后完全相等」才可能得分 1.0；精确命中已在上面处理。
      candidates = _entries.entries.where(
        (e) => normalizeTmText(e.key) == qNorm,
      );
    } else {
      _ensureIndex();
      final keys = <String>{};
      for (final g in qCounts.keys) {
        final postings = _gramIndex[g];
        if (postings != null) keys.addAll(postings);
      }
      candidates = keys.map((k) => MapEntry(k, _entries[k]!));
    }

    TmMatch? best;
    for (final entry in candidates) {
      if (excludeSource != null && entry.key == excludeSource) continue;
      if (_placeholderSignature(entry.key) != qSig) continue;
      final candidateNorm = normalizeTmText(entry.key);
      // 长度上界剪枝：这是必要条件，不会漏掉原本能达到阈值的候选。
      if (threshold > 0 &&
          !_lengthCanReachThreshold(qNorm.length, candidateNorm.length, threshold)) {
        continue;
      }
      final score = _bigramDicePrepared(qNorm, qCounts, candidateNorm);
      if (score < threshold) continue;
      if (best == null || score > best.score) {
        best = TmMatch(
          source: entry.key,
          translation: entry.value,
          score: score,
        );
      }
    }
    return best;
  }

  /// 批量预填：返回 {key: 译文}，命中的 key 从待译集合中剔除由调用方完成。
  /// 同时返回 {key: 命中来源说明} 供 UI 提示「模糊复用 xxx」。
  ({Map<String, String> filled, Map<String, String> notes}) prefill(
    Map<String, String> flat, {
    double threshold = kTmDefaultThreshold,
  }) {
    final filled = <String, String>{};
    final notes = <String, String>{};
    flat.forEach((key, en) {
      final hit = findSimilar(en, threshold: threshold, excludeSource: en);
      if (hit == null) return;
      filled[key] = hit.translation;
      if (hit.score < 1.0) {
        notes[key] =
            'TM 模糊复用「${hit.source}」译文（相似度 ${(hit.score * 100).toStringAsFixed(0)}%）';
      }
    });
    return (filled: filled, notes: notes);
  }

  Map<String, String> toMap() => Map<String, String>.from(_entries);

  String toJson() => jsonEncode(_entries);
}

/// 设置页保存汇总用的纯文本提示（不依赖 Flutter，便于单测）。
///
/// [successful] = 本次成功写入的记忆条数，[failed] = 未成功持久化的条数。
String formatTmSaveWarnings({
  required int successful,
  required int failed,
  String? failureReason,
}) {
  if (failed == 0) {
    return successful > 0 ? '翻译记忆已保存（新增 $successful 条）。' : '翻译记忆已保存。';
  }
  final detail = failureReason == null || failureReason.isEmpty
      ? ''
      : '（$failureReason）';
  return '翻译记忆有新内容，但保存失败：本次 $successful 条已写入、'
      '$failed 条仅保留在内存中$detail。请检查数据目录权限或稍后重试。';
}

/// 把翻译记忆包装到任意 backend 外层：命中直接返回，未命中交给原 backend，
/// 再把成功译文写回记忆库。用于「跨会话复用历史译文」。
WorkshopTmBackend withTranslationMemory(
  WorkshopTmBackend backend,
  TranslationMemory memory, {
  double threshold = kTmDefaultThreshold,
  void Function(Map<String, String> notes)? onNotes,
}) {
  return (flat) async {
    final hit = memory.prefill(flat, threshold: threshold);
    onNotes?.call(hit.notes);
    final miss = <String, String>{};
    flat.forEach((key, en) {
      if (!hit.filled.containsKey(key)) miss[key] = en;
    });
    if (miss.isEmpty) return (hit.filled, hit.notes.values.toList());
    final (translated, warnings) = await backend(miss);
    translated.forEach((key, zh) {
      final src = miss[key];
      if (src != null && zh.trim().isNotEmpty && zh.trim() != src) {
        memory.remember(src, zh);
      }
    });
    return ({...hit.filled, ...translated}, [...warnings, ...hit.notes.values]);
  };
}

typedef WorkshopTmBackend =
    Future<(Map<String, String>, List<String>)> Function(
      Map<String, String> flat,
    );
