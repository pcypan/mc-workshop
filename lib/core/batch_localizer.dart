/// 批量汉化的两阶段编排（纯 Dart，便于脱离 UI 回归）。
///
/// 旧流程逐 mod 串行 `localizeSingleJar`：每个 mod 各自分批请求，末批常常
/// 装不满 40 条却仍要付一次完整往返。这里改成：
///   1. 逐 jar 解析 + 词库预填（本地、单项失败隔离）；
///   2. 把所有 mod 的 remaining 按源文本去重后**一次**交给后端合批翻译；
///   3. 译文分发回各自 jar，由 UI 逐个打包（打包仍在 isolate 内异步执行）。
library;

import 'glossary_audit.dart';
import 'localizer.dart';

/// 单个 jar 的准备结果。
///
/// [preps] 包含该 jar 的全部语言目标（多命名空间 JAR 如 Xaero 会有多个）；
/// [prep] 保留为「首个目标」的便捷访问，供单语言包调用方使用。
class BatchPrepItem {
  final String jarPath;
  final List<LocalizationPrep> preps;
  const BatchPrepItem(this.jarPath, this.preps);

  /// 首个语言目标（兼容旧单目标调用方）。
  LocalizationPrep get prep => preps.first;
}

class BatchPrepResult {
  final List<BatchPrepItem> ok;
  final Map<String, String> errors; // jarPath -> 错误信息

  /// 非致命告警（如次要命名空间解析失败被跳过）。
  final List<String> warnings;
  const BatchPrepResult(this.ok, this.errors, {this.warnings = const []});
}

/// 阶段 1：解析所有 jar。单个损坏的 jar 只影响自己，其余继续。
Future<BatchPrepResult> prepareBatchJars(
  Iterable<String> jarPaths, {
  Map<String, String> glossary = const {},
  bool useFuzzy = true,
  Set<GlossaryTermType>? termTypes,
  bool Function()? isCancelled,
  void Function(String jarPath, String phase)? onPhase,
}) async {
  final paths = jarPaths.toList();
  // 解析全部挪到常驻后台 worker：词库只传一次，模糊索引在 worker 里只建一次；
  // 每包开始前回调 onPhase 供 UI 标「处理中」，取消时立即 kill worker。
  final outcomes = await prepareLocalizationsProgressively(
    paths,
    glossary: glossary,
    useFuzzy: useFuzzy,
    termTypes: termTypes,
    isCancelled: isCancelled,
    onStart: (_, path) => onPhase?.call(path, '解析中…'),
  );
  final ok = <BatchPrepItem>[];
  final errors = <String, String>{};
  final warnings = <String>[];
  for (var i = 0; i < paths.length; i++) {
    final o = outcomes[i];
    if (o == null) continue; // 已取消，未解析
    if (o.preps.isNotEmpty) {
      ok.add(BatchPrepItem(paths[i], o.preps));
      warnings.addAll(o.warnings);
    } else {
      errors[paths[i]] = o.error ?? '解析失败';
    }
  }
  return BatchPrepResult(ok, errors, warnings: warnings);
}

/// 一个代表键需要回填到的位置（哪个 jar 的哪个语言目标、哪个原始键）
class _Target {
  final String jar;
  final String sourceEntry;
  final String key;
  const _Target(this.jar, this.sourceEntry, this.key);
}

class BatchTranslationResult {
  /// jarPath → 源语言条目（sourceEntry）→ {原始键: 译文}
  /// （只包含本次需要机翻的 remaining 部分）。
  final Map<String, Map<String, Map<String, String>>> byJar;
  final List<String> warnings;
  final int uniqueTexts; // 去重后真正交给后端的唯一源文本数
  final int originalTexts; // 去重前的条目数
  final bool calledBackend;
  const BatchTranslationResult({
    required this.byJar,
    required this.warnings,
    required this.uniqueTexts,
    required this.originalTexts,
    required this.calledBackend,
  });
  int get savedRequests => originalTexts - uniqueTexts;

  /// 取某个语言目标（sourceEntry）的机翻译文。
  Map<String, String>? forTarget(String jarPath, String sourceEntry) =>
      byJar[jarPath]?[sourceEntry];
}

/// 阶段 2：跨 mod 合批翻译。
///
/// 相同源文本（哪怕来自不同 mod、键名不同）只保留一个代表键；代表键尽量
/// 沿用第一次出现的真实键名，便于模型借键名理解语境。后端进度回调由调用方
/// 在构造 [backend] 时绑定（engineToBackend 已经支持）。
Future<BatchTranslationResult> translateBatchJars(
  List<BatchPrepItem> preps, {
  required Future<(Map<String, String>, List<String>)> Function(
    Map<String, String>,
  )
  backend,
}) async {
  final byJar = <String, Map<String, Map<String, String>>>{
    for (final p in preps)
      p.jarPath: {
        for (final prep in p.preps) prep.sourceEntry: <String, String>{},
      },
  };
  final byText = <String, String>{}; // 源文本 -> 代表键
  final globalFlat = <String, String>{}; // 代表键 -> 源文本
  final targets = <String, List<_Target>>{};
  final used = <String>{};
  var originalTexts = 0;

  for (final p in preps) {
    for (final prep in p.preps) {
      prep.remaining.forEach((k, en) {
        originalTexts++;
        final rep = byText.putIfAbsent(en, () {
          var candidate = k;
          var n = 2;
          while (!used.add(candidate)) {
            candidate = '$k#$n';
            n++;
          }
          globalFlat[candidate] = en;
          return candidate;
        });
        targets
            .putIfAbsent(rep, () => <_Target>[])
            .add(_Target(p.jarPath, prep.sourceEntry, k));
      });
    }
  }

  if (globalFlat.isEmpty) {
    // 全部命中词库 / 已有中文：不发任何网络请求，直接打包。
    return BatchTranslationResult(
      byJar: byJar,
      warnings: const [],
      uniqueTexts: 0,
      originalTexts: originalTexts,
      calledBackend: false,
    );
  }

  final (tr, warnings) = await backend(globalFlat);
  targets.forEach((rep, ts) {
    // 后端漏返该键时保留原文，与 translateOpenai 的失败回填行为一致。
    final zh = tr[rep] ?? globalFlat[rep] ?? '';
    for (final t in ts) {
      byJar[t.jar]![t.sourceEntry]![t.key] = zh;
    }
  });
  return BatchTranslationResult(
    byJar: byJar,
    warnings: warnings,
    uniqueTexts: globalFlat.length,
    originalTexts: originalTexts,
    calledBackend: true,
  );
}

/// 阶段 3 用：把「已有中文 + 词库预填 + 本次机翻」合成单个语言目标的最终译文表。
Map<String, String> mergedTranslationsForPrep(
  LocalizationPrep prep,
  Map<String, String>? translated,
) => {...prep.baseTranslations, ...prep.prefilled, ...?translated};

/// 旧单目标入口：等价于对 [BatchPrepItem.prep] 调用 [mergedTranslationsForPrep]。
Map<String, String> mergedTranslationsForJar(
  BatchPrepItem item,
  Map<String, String>? translated,
) => mergedTranslationsForPrep(item.prep, translated);
