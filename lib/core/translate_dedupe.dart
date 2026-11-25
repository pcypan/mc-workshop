/// 翻译前的「同文案去重」工具（纯 Dart）。
///
/// MC 语言文件里 Yes / No / Enabled / %s 之类文本会成百上千次重复出现，
/// 按「键」逐条发给在线大模型既费额度又拖慢整批。这里按源文本合并成一组，
/// 只请求一次，再把译文回填到所有同文键。
library;

class DedupedFlat {
  /// 代表键 -> 源文本（去重后的、真正要交给后端的字典）
  final Map<String, String> flat;

  /// 代表键 -> 该文本对应的全部原始键
  final Map<String, List<String>> groups;
  const DedupedFlat(this.flat, this.groups);

  int get originalCount =>
      groups.values.fold(0, (sum, keys) => sum + keys.length);
  int get uniqueCount => flat.length;
  int get savedRequests => originalCount - uniqueCount;
}

/// 按源文本去重。代表键尽量沿用第一次出现的原始键名（保留键名语义，
/// 便于模型理解语境）；重名或跨 mod 撞键时追加 `#2`、`#3` 保证唯一。
DedupedFlat dedupeBySource(Map<String, String> flat) {
  final byText = <String, String>{};
  final out = <String, String>{};
  final groups = <String, List<String>>{};
  final used = <String>{};
  flat.forEach((k, en) {
    final rep = byText.putIfAbsent(en, () {
      var candidate = k;
      var n = 2;
      while (!used.add(candidate)) {
        candidate = '$k#$n';
        n++;
      }
      out[candidate] = en;
      return candidate;
    });
    groups.putIfAbsent(rep, () => <String>[]).add(k);
  });
  return DedupedFlat(out, groups);
}

/// 把去重后的译文展开回原始键。后端漏返某个代表键时保留原文，
/// 与 translateOpenai 失败回填原文的既有行为一致。
Map<String, String> expandDedupedTranslations(
  Map<String, String> dedupedTr,
  DedupedFlat deduped,
) {
  final result = <String, String>{};
  deduped.groups.forEach((rep, keys) {
    final zh = dedupedTr[rep] ?? deduped.flat[rep] ?? '';
    for (final k in keys) {
      result[k] = zh;
    }
  });
  return result;
}
