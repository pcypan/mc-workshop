/// 翻译前预检（借鉴 Glowstone 的「自带中文检测 / 跳过」与 Aaalice 的条目统计）。
///
/// 翻译前先算清账：哪些 Mod 自带 zh_cn 可跳过、词库能预填多少、缓存能命中多少、
/// 真正需要联网翻译多少条、预估消耗多少 token。避免用户点了翻译才发现白跑。
///
/// 纯 Dart，可单测；UI 层拿结果展示面板并据此提示。
library;

import 'workshop_localizer.dart' show WorkshopEntry;

class PreflightItem {
  final String name;
  final String path;
  final int totalKeys;
  final int existingZh;
  final int prefilled;
  final int cacheHits;
  final int needTranslate;

  const PreflightItem({
    required this.name,
    required this.path,
    required this.totalKeys,
    required this.existingZh,
    required this.prefilled,
    required this.cacheHits,
    required this.needTranslate,
  });

  /// 自带中文覆盖是否已达 100%（无需翻译）。
  bool get fullyLocalized => totalKeys > 0 && existingZh >= totalKeys;

  /// 完全无需联网（自带中文或词库已覆盖全部剩余）。
  bool get canSkip => needTranslate == 0;
}

class PreflightReport {
  final List<PreflightItem> items;
  final int totalKeys;
  final int needTranslate;
  final int cacheHits;
  final int prefilled;
  final int skipCount;
  final int estimatedTokens;

  const PreflightReport({
    required this.items,
    required this.totalKeys,
    required this.needTranslate,
    required this.cacheHits,
    required this.prefilled,
    required this.skipCount,
    required this.estimatedTokens,
  });

  /// 离线覆盖率（0-100）：自带中文 + 词库预填 + 缓存命中，这些都不消耗免费额度。
  int get offlinePercent => totalKeys == 0
      ? 0
      : ((totalKeys - needTranslate) * 100 / totalKeys).round();

  /// 需要联网的条数占总量百分比，配合 [offlinePercent] 展示"省了多少额度"。
  int get onlinePercent => 100 - offlinePercent;
}

/// 生成预检报告。
///
/// [entry] 列表来自 scanWorkshopDirectory；[cacheHas] 判断某源文本是否在翻译缓存命中；
/// [tokenPerKey] 每条预估 token（英文词条 + JSON 开销，默认 12）。
PreflightReport buildPreflightReport(
  List<WorkshopEntry> entries, {
  required bool Function(String source) cacheHas,
  int tokenPerKey = 12,
}) {
  final items = <PreflightItem>[];
  var total = 0;
  var need = 0;
  var hits = 0;
  var prefilled = 0;
  var skip = 0;

  for (final e in entries) {
    if (!e.selected || e.prep == null) continue;
    final prep = e.prep!;
    final existing = e.existingKeys;
    final pf = prep.prefilled.length;
    var cacheCount = 0;
    var needCount = 0;
    // remaining 是词库预填后剩下的键；其中已有中文译文的按已有算，其余查缓存。
    for (final source in prep.remaining.values) {
      if (cacheHas(source)) {
        cacheCount++;
      } else {
        needCount++;
      }
    }
    final item = PreflightItem(
      name: e.name,
      path: e.path,
      totalKeys: e.totalKeys,
      existingZh: existing,
      prefilled: pf,
      cacheHits: cacheCount,
      needTranslate: needCount,
    );
    items.add(item);
    total += e.totalKeys;
    need += needCount;
    hits += cacheCount;
    prefilled += pf;
    if (item.canSkip || item.fullyLocalized) skip++;
  }

  return PreflightReport(
    items: items,
    totalKeys: total,
    needTranslate: need,
    cacheHits: hits,
    prefilled: prefilled,
    skipCount: skip,
    estimatedTokens: need * tokenPerKey,
  );
}
