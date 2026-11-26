/// PCL2 风格的本地中文模糊搜索算法（纯 Dart，便于脱离 UI 单测）。
///
/// 严格按 PCL `ModBase.vb` 的 `SearchSimilarity` / `Search` 翻译：
/// - 相似度：最长公共子串贪心匹配 + 长度加成（1.4^n）+ 位置加成，
///   再乘以源长度惩罚与短查询系数；匹配过的源字符会被挖空避免重复计分。
/// - 完全匹配（query 按空格分段后每段都出现在任一搜索源）优先于模糊结果；
///   模糊结果按相似度降序，且受最低相似度与最大条数限制。
/// - 多结果拼英文词：改写 PCL 的拼词逻辑，用本项目记录里更干净的
///   `slug` + `english` 字段替代从中文标题里抠英文，去停用词与版本号。
library;

import 'dart:math' as math;

import 'mod_names.dart' show ModNameRecord;
import 'zh_converter.dart' show toSimplifiedChinese;

/// PCL `SearchSimilarity`：把 [query] 对 [source] 的相似度映射到 (0, +∞)。
///
/// 越大越相关；完全无公共子串时为 0。大小写与空格不敏感。
double searchSimilarity(
  String source,
  String query, {
  String? normalizedQuery,
}) {
  var work = source.toLowerCase().replaceAll(' ', '');
  final qry = normalizedQuery ?? query.toLowerCase().replaceAll(' ', '');
  final sourceLength = work.length;
  final queryLength = qry.length;
  if (sourceLength == 0 || queryLength == 0) return 0;

  var qp = 0;
  var lenSum = 0.0;
  while (qp < queryLength) {
    var sp = 0;
    var lenMax = 0;
    var spMax = 0;
    while (sp < work.length) {
      var len = 0;
      while (qp + len < queryLength &&
          sp + len < work.length &&
          work.codeUnitAt(sp + len) == qry.codeUnitAt(qp + len)) {
        len++;
      }
      if (len > lenMax) {
        lenMax = len;
        spMax = sp;
      }
      sp += len > 0 ? len : 1;
    }
    if (lenMax > 0) {
      // 挖掉已匹配段，避免同一段源字符被重复计分（PCL 原样逻辑）。
      work = work.substring(0, spMax) +
          (work.length > spMax + lenMax
              ? work.substring(spMax + lenMax)
              : '');
      var inc = math.pow(1.4, 3 + lenMax).toDouble() - 3.6;
      inc *= 1 + 0.3 * math.max(0, 3 - (qp - spMax).abs());
      lenSum += inc;
    }
    qp += lenMax > 0 ? lenMax : 1;
  }

  var result = (lenSum / queryLength) * (3 / math.sqrt(sourceLength + 15));
  if (queryLength <= 2) result *= 3 - queryLength;
  return result;
}

/// PCL `ContainsF(part, ignoreCase:=true)`：大小写不敏感包含。
bool _containsIgnoreCase(String source, String part) =>
    source.toLowerCase().contains(part.toLowerCase());

/// 一条待搜索项：[source] 为 (文本, 权重) 列表，与 PCL `SearchEntry` 对应。
class PclSearchEntry<T> {
  PclSearchEntry(this.item, this.source);

  final T item;
  final List<(String, double)> source;

  /// 由 [pclSearch] 填充分数。
  double similarity = 0;

  /// query 每段都能在任一搜索源里找到时为 true。
  bool absoluteRight = false;
}

/// PCL `Search`：按 (完全匹配优先, 相似度降序) 排序并截取结果。
///
/// [maxBlurCount] 对应 PCL 的 `MaxBlurCount`（模糊结果上限），
/// [minBlurSimilarity] 对应 `MinBlurSimilarity`（模糊结果最低相似度）。
List<PclSearchEntry<T>> pclSearch<T>(
  List<PclSearchEntry<T>> entries,
  String query, {
  int maxBlurCount = 3,
  double minBlurSimilarity = 0.1,
}) {
  if (entries.isEmpty || query.trim().isEmpty) return const [];

  // query 分段只算一次（原来每条记录都重复 split，3 万条下是可观的开销）。
  final parts = query.split(' ').where((p) => p.isNotEmpty).toList();
  final normalizedQuery = query.toLowerCase().replaceAll(' ', '');
  for (final entry in entries) {
    var weighted = 0.0;
    var totalWeight = 0.0;
    for (final (text, weight) in entry.source) {
      weighted += searchSimilarity(text, query, normalizedQuery: normalizedQuery) * weight;
      totalWeight += weight;
    }
    entry.similarity = totalWeight == 0 ? 0 : weighted / totalWeight;
    entry.absoluteRight = parts.isNotEmpty &&
        parts.every((p) => entry.source.any((s) => _containsIgnoreCase(s.$1, p)));
  }

  // 稳定排序：完全匹配 > 相似度 > 原顺序（PCL 的 Sort 不稳定，这里固定顺序
  // 便于复现与测试）。
  final indexed = entries.asMap().entries.toList();
  indexed.sort((a, b) {
    final x = a.value;
    final y = b.value;
    if (x.absoluteRight != y.absoluteRight) return x.absoluteRight ? -1 : 1;
    final cmp = y.similarity.compareTo(x.similarity);
    return cmp != 0 ? cmp : a.key.compareTo(b.key);
  });

  final result = <PclSearchEntry<T>>[];
  var blurCount = 0;
  for (final indexedEntry in indexed) {
    final entry = indexedEntry.value;
    if (entry.absoluteRight) {
      result.add(entry);
    } else {
      if (entry.similarity < minBlurSimilarity || blurCount >= maxBlurCount) {
        break;
      }
      result.add(entry);
      blurCount++;
    }
  }
  return result;
}

/// PCL 中文搜索去除的连接词与数字词。
const Set<String> kPclEnglishStopwords = <String>{
  'the', 'of', 'a', 'mod', 'and', 'ftb',
};

final RegExp _versionToken = RegExp(r'^\d+(\.\d+)*$');

/// 把 PCL 模糊搜索结果拼成用于海外平台搜索的英文关键词。
///
/// PCL 取最多 5 条、最多拼 3 条模糊结果，每条用 slug + 中文名里的英文；
/// 本项目直接取记录里更干净的 `slug` + `english`，去掉停用词与版本号。
String pclBuildEnglishKeyword(
  List<PclSearchEntry<ModNameRecord>> results, {
  Set<String> stopwords = kPclEnglishStopwords,
  int maxResults = 5,
  int maxBlurResults = 3,
}) {
  if (results.isEmpty) return '';
  final words = <String>[];
  final count = math.min(maxResults, results.length);
  // PCL 原版：`If Not AbsoluteRight AndAlso i >= Min(2, Count - 1) Then Exit`。
  // 即最多拼前 (maxBlurResults+1) 条，除非它们都是完全匹配。
  final blurCutoff = math.min(maxBlurResults, count - 1);
  for (var i = 0; i < count; i++) {
    final entry = results[i];
    if (!entry.absoluteRight && i >= blurCutoff) break;
    final rec = entry.item;
    final slug = rec.slug.replaceAll(RegExp(r'[/\-]+'), ' ');
    final english = rec.english
        .replaceAll(RegExp(r'[()\[\]{}:,/]+'), ' ')
        .toLowerCase();
    for (final token in '$slug $english'.split(RegExp(r'\s+'))) {
      final w = token.trim();
      if (w.isEmpty || stopwords.contains(w) || _versionToken.hasMatch(w)) {
        continue;
      }
      words.add(w);
    }
  }
  return words.join(' ');
}

/// 把译名表记录转成 PCL 搜索项：中文名 + slug + 英文名拼成一个搜索源（权重 1），
/// 与 PCL `ChineseName & CF slug & MR slug` 的做法一致；繁体输入先归一为简体。
PclSearchEntry<ModNameRecord> pclEntryForRecord(ModNameRecord rec) {
  final source = <String>[
    toSimplifiedChinese(rec.chinese),
    toSimplifiedChinese(rec.slug),
    toSimplifiedChinese(rec.english),
  ].where((s) => s.isNotEmpty).join(' ');
  return PclSearchEntry<ModNameRecord>(rec, [(source, 1.0)]);
}
