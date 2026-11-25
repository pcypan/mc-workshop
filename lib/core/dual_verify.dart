/// 双模型交叉验证（借鉴 AiNiee 的双模型比对）。
///
/// 主模型翻完后，用次模型对同一批源文本再翻一次，比较两份译文：
/// - 完全一致：高置信，静默通过；
/// - 不一致：保留主译文（避免抖动），但给出「差异项」清单供质检/人工关注，
///   并且只把次模型里「主译文占位符有问题时」的更优版本替换进去。
///
/// 成本翻倍（两次请求），因此默认关闭，由用户显式开启。纯 Dart 可单测。
library;

import 'placeholders.dart' show checkTranslationKeepsPlaceholders;

/// 一条模型分歧。
class VerifyDisagreement {
  final String key;
  final String source;
  final String primary;
  final String secondary;

  const VerifyDisagreement({
    required this.key,
    required this.source,
    required this.primary,
    required this.secondary,
  });
}

class DualVerifyResult {
  /// 最终译文（主译文为准，仅在主译文占位符错误且次译文正确时替换）。
  final Map<String, String> translations;

  /// 两模型不一致的条目，供质检关注。
  final List<VerifyDisagreement> disagreements;

  /// 因主译文占位符错误而改用次译文的条数。
  final int rescued;

  const DualVerifyResult({
    required this.translations,
    this.disagreements = const [],
    this.rescued = 0,
  });
}

/// 比较主/次两份译文，产出最终译文与分歧清单。纯函数，无网络。
DualVerifyResult mergeDualTranslations({
  required Map<String, String> source,
  required Map<String, String> primary,
  required Map<String, String> secondary,
}) {
  final out = <String, String>{};
  final disagreements = <VerifyDisagreement>[];
  var rescued = 0;

  for (final entry in source.entries) {
    final k = entry.key;
    final src = entry.value;
    final p = primary[k]?.trim() ?? '';
    final s = secondary[k]?.trim() ?? '';

    // 主译文缺失/占位符坏，而次译文可用 → 用次译文抢救。
    final pBroken = p.isEmpty || checkTranslationKeepsPlaceholders(src, p).isNotEmpty;
    final sGood = s.isNotEmpty && checkTranslationKeepsPlaceholders(src, s).isEmpty;
    if (pBroken && sGood) {
      out[k] = s;
      rescued++;
      continue;
    }

    // 默认保留主译文；两模型不同则记为分歧供人工/质检关注。
    out[k] = p.isNotEmpty ? p : src;
    if (p.isNotEmpty && s.isNotEmpty && p != s) {
      disagreements.add(VerifyDisagreement(
        key: k,
        source: src,
        primary: p,
        secondary: s,
      ));
    }
  }
  return DualVerifyResult(
    translations: out,
    disagreements: disagreements,
    rescued: rescued,
  );
}

/// 把 backend 包装成「双模型交叉验证」backend。
/// [secondaryBackend] 只用于复核；网络失败时降级为主译文，不中断链路。
typedef VerifyBackend =
    Future<(Map<String, String>, List<String>)> Function(Map<String, String> flat);

VerifyBackend withDualVerification(
  VerifyBackend primaryBackend,
  VerifyBackend secondaryBackend, {
  void Function(DualVerifyResult result)? onResult,
}) {
  return (flat) async {
    final (primary, primaryWarnings) = await primaryBackend(flat);
    try {
      final (secondary, _) = await secondaryBackend(flat);
      final merged = mergeDualTranslations(
        source: flat,
        primary: primary,
        secondary: secondary,
      );
      onResult?.call(merged);
      final notes = <String>[];
      if (merged.rescued > 0) {
        notes.add('交叉验证：抢救 ${merged.rescued} 条（主译文占位符异常）');
      }
      if (merged.disagreements.isNotEmpty) {
        notes.add('交叉验证：${merged.disagreements.length} 条译文分歧，建议质检复查');
      }
      return (merged.translations, [...primaryWarnings, ...notes]);
    } catch (_) {
      // 次模型失败：不影响主译文，静默降级。
      return (primary, primaryWarnings);
    }
  };
}
