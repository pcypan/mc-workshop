/// 单 jar 汉化流程编排：提取 → 解析 → 预填 → 翻译 → 写回 → 重打包。
///
/// 移植自 Python 版 `mc_mod_localizer.py` 的单文件汉化逻辑 + `mc_localizer_core.py`
/// 的核心函数，串成一个可独立调用的完整流程（供 UI 层调用）。
library;

import 'glossary.dart';
import 'glossary_audit.dart';
import 'jar_utils.dart';
import 'lang_parser.dart';
import 'online_dict.dart';
import 'openai_translate.dart';
import 'placeholders.dart';

/// 单 jar 汉化结果
class LocalizeResult {
  final String outPath;
  final String? backupPath;

  /// 原 jar 带签名：**没写回也不改字节**（签名 jar 一律跳过，见 [signedSkipped]）。
  /// 旧语义「已移除 META-INF 签名」已废弃，UI 文案不要再写「已移除签名」。
  final bool signed;
  final int totalKeys;
  final int prefilledKeys;
  final int translatedKeys;
  final List<String> warnings1;
  final String? sourceLangEntry;
  final String? zhEntry;
  final Map<String, String>? mergedGlossary; // 回填后的完整术语表（未开启合并时为 null）
  final List<UntranslatedEntry> untranslated; // 仍是英文/为空的键清单

  /// 因原 jar 带签名而跳过写回：中文没有进 jar，[outPath] 为空串。
  /// UI 应提示「请改用汉化资源包（mcworkshop_zh）覆盖该 mod 的语言文件」。
  final bool signedSkipped;

  LocalizeResult({
    required this.outPath,
    this.backupPath,
    this.signed = false,
    this.signedSkipped = false,
    this.totalKeys = 0,
    this.prefilledKeys = 0,
    this.translatedKeys = 0,
    this.warnings1 = const [],
    this.sourceLangEntry,
    this.zhEntry,
    this.mergedGlossary,
    this.untranslated = const [],
  });
}

/// 汉化单文件 jar 的完整流程。
///
/// [jarPath] 原 jar 路径；[backend] 翻译函数（flat -> translations），
/// 离线后端/机翻后端由 UI 层组装后传入；[glossary] 合并后的有效术语表。
Future<LocalizeResult> localizeSingleJar(
  String jarPath, {
  required Future<(Map<String, String>, List<String>)> Function(
    Map<String, String>,
  )
  backend,
  Map<String, String> glossary = const {},
  bool useFuzzy = true,
  String? outDir,
  bool noBackup = false,
  bool mergeBackToGlossary = true,
  Set<GlossaryTermType>? termTypes,
  JarBackupMode backupMode = JarBackupMode.copyDisabled,
  bool inPlace = false,
  bool useOnlineDict = true,
}) async {
  final prep = prepareLocalization(
    jarPath,
    glossary: glossary,
    useFuzzy: useFuzzy,
    termTypes: termTypes,
  );
  // 在线标准译文：本地词库未命中的 remaining 先查一次社区标准词典，
  // 命中（含中文的标准译文）直接当预填结果，不再消耗 LLM token。
  // 网络失败 / 超时 / 无结果时 queryStandardTranslations 返回空表，
  // 静默降级到 backend —— 绝不影响汉化主流程。
  var remaining = prep.remaining;
  final prefilled = <String, String>{...prep.prefilled};
  if (useOnlineDict && remaining.isNotEmpty) {
    final std = await queryStandardTranslations(remaining);
    if (std.isNotEmpty) {
      remaining = Map<String, String>.from(remaining)..removeWhere(
        (k, _) => std.containsKey(k),
      );
      prefilled.addAll(std);
    }
  }
  final (tr, warnings1) = await backend(remaining);
  final merged = <String, String>{
    ...prep.baseTranslations,
    ...prefilled,
    ...tr,
  };
  return packLocalization(
    jarPath,
    prep,
    merged,
    outDir: outDir,
    noBackup: noBackup,
    // 明确透传：把「生效词库」作为回填排除底子（否则 delta 会把内置词
    // 与用户已有词误当新词），并尊重用户的 mergeBack 开关。
    glossary: glossary,
    mergeBackToGlossary: mergeBackToGlossary,
    warnings: warnings1,
    backupMode: backupMode,
    inPlace: inPlace,
  );
}

/// 本地化准备工作：提取并解析语言文件、合并已有中文、术语表预填。
/// 返回数据供翻译和打包使用；拆出来是为了支持「翻译预览后再打包」。
LocalizationPrep prepareLocalization(
  String jarPath, {
  Map<String, String> glossary = const {},
  bool useFuzzy = true,
  Set<GlossaryTermType>? termTypes,
}) {
  // 1. 找语言文件，选英文源
  final langFiles = findLangFiles(jarPath);
  if (langFiles.isEmpty) {
    throw Exception('jar 中未找到语言文件（assets/*/lang/）');
  }
  String? sourceEntry;
  String? enFallback;
  for (final f in langFiles) {
    final code = getLangCode(f).toLowerCase();
    if (code == 'en_us') {
      sourceEntry = f;
      break;
    }
    // 退而求其次：任意英文变体（en_gb / en_uk / ...）也可作为源语言
    if (enFallback == null && code.startsWith('en_')) {
      enFallback = f;
    }
  }
  // 优先 en_us → 其次任意 en_* 英文变体 → 再首选项（避免把非英文当源语言）
  sourceEntry ??= enFallback ?? langFiles.first;

  // 2. 解析源语言
  final srcBytes = readEntry(jarPath, sourceEntry);
  // .snbt（1.20.4+）是 JSON 兼容结构，复用 JSON 解析即可。
  final isJson =
      sourceEntry.endsWith('.json') || sourceEntry.endsWith('.snbt');
  final ParsedLang parsed;
  try {
    parsed = parseLangBytes(srcBytes, isJson);
  } on FormatException catch (e) {
    throw Exception('语言文件解析失败：${e.message}');
  }
  final flat = parsed.flat;
  if (flat.isEmpty) {
    throw Exception('语言文件为空或无法解析');
  }

  // 3. 合并已有中文（增量）
  final existingZh = loadExistingZhInto(jarPath, sourceEntry);
  final baseFlat = <String, String>{...flat};
  final baseTranslations = <String, String>{};
  baseFlat.forEach((k, en) {
    final existing = existingZh[k];
    if (existing != null && existing.trim().isNotEmpty && hasCjk(existing)) {
      baseTranslations[k] = existing;
    }
  });
  // jar 自带 zh_cn 里有、但 en_us 里没有的官方中文条目（历史/额外键）。
  // zh_cn 文件是整文件覆盖：导出资源包或写回 jar 时不带上它们，这些原本
  // 已中文化的条目会掉回 en_us，表现为「装了汉化包反而变英文」。
  final extraZh = <String, String>{
    for (final e in existingZh.entries)
      if (!baseFlat.containsKey(e.key) &&
          e.value.trim().isNotEmpty &&
          hasCjk(e.value))
        e.key: e.value,
  };

  // 4. 术语表预填（精确 + 模糊）
  final (prefilled, remainingRaw, _) = applyGlossaryFuzzy(
    baseFlat,
    glossary,
    useFuzzy: useFuzzy,
    termTypes: termTypes,
  );
  // 5. 已含官方中文的条目不算「待译」。
  // 否则对已汉化 jar 再跑一遍会把它们整批重翻一次（纯白烧 token），
  // 而且会让「第二次执行应无待译」这个语义永远不成立。
  final remaining = Map<String, String>.from(remainingRaw)
    ..removeWhere((k, _) => baseTranslations.containsKey(k));

  return LocalizationPrep(
    jarPath: jarPath,
    sourceEntry: sourceEntry,
    meta: parsed.meta,
    baseFlat: baseFlat,
    baseTranslations: baseTranslations,
    prefilled: prefilled,
    remaining: remaining,
    extraZh: extraZh,
  );
}

/// 本地化中间数据（prepareLocalization 的产出）
class LocalizationPrep {
  final String jarPath;
  final String sourceEntry;
  final LangMeta meta;
  final Map<String, String> baseFlat;
  final Map<String, String> baseTranslations;
  final Map<String, String> prefilled;
  final Map<String, String> remaining;

  /// jar 自带 zh_cn 里 en_us 没有的额外中文条目，序列化时原样带上，
  /// 避免整文件覆盖把它们冲掉（详见 [prepareLocalization] 第 3 步）。
  final Map<String, String> extraZh;

  LocalizationPrep({
    required this.jarPath,
    required this.sourceEntry,
    required this.meta,
    required this.baseFlat,
    required this.baseTranslations,
    required this.prefilled,
    required this.remaining,
    this.extraZh = const {},
  });

  /// 用最终译文序列化中文文件并重打包（异步，isolate 内执行避免冻结 UI）
  Future<LocalizeResult> pack(
    Map<String, String> mergedTranslations, {
    String? outDir,
    bool noBackup = false,
    bool mergeBackToGlossary = true,
    Map<String, String> glossary = const {},
    List<String> warnings = const [],
    JarBackupMode backupMode = JarBackupMode.copyDisabled,
    bool inPlace = false,
  }) async {
    final zhBytes = serializeLangZh(
      baseFlat,
      meta,
      mergedTranslations,
      extra: extraZh,
    );
    final result = await repackJarAsync(
      jarPath,
      sourceEntry,
      zhBytes,
      outDir: outDir,
      noBackup: noBackup,
      backupMode: backupMode,
      inPlace: inPlace,
    );
    // 签名 jar：走不到 jar 改写，语言文件交给汉化资源包
    // （`resourcepacks/mcworkshop_zh/assets/<modid>/lang/zh_cn.*`），
    // 这里只回一个「未写回」的结果 + 告警，绝不破坏签名。
    // 注意 translatedKeys 用 countTranslatedKeys：未写回时不能把「已有中文/
    // 词库预填」重复计成新译，否则批量页会虚报翻译条数。
    if (result.skippedSigned) {
      return LocalizeResult(
        outPath: result.outPath,
        signed: true,
        signedSkipped: true,
        totalKeys: baseFlat.length,
        prefilledKeys: prefilled.length,
        translatedKeys: countTranslatedKeys(
          mergedTranslations,
          baseTranslations,
          prefilled,
        ),
        warnings1: [
          ...warnings,
          if (result.skipReason != null) result.skipReason!,
        ],
        sourceLangEntry: sourceEntry,
        zhEntry: result.zhEntry ?? zhEntryName(sourceEntry),
        untranslated: findUntranslatedKeys(baseFlat, mergedTranslations),
      );
    }
    Map<String, String>? finalGlossary;
    if (mergeBackToGlossary) {
      finalGlossary = mergeTranslationsIntoGlossary(
        glossary,
        baseFlat,
        mergedTranslations,
      );
    }
    return LocalizeResult(
      outPath: result.outPath,
      backupPath: result.backupPath,
      signed: result.signed,
      totalKeys: baseFlat.length,
      prefilledKeys: prefilled.length,
      translatedKeys: countTranslatedKeys(
        mergedTranslations,
        baseTranslations,
        prefilled,
      ),
      warnings1: [
        ...warnings,
        if (result.backupWarning != null) result.backupWarning!,
      ],
      sourceLangEntry: sourceEntry,
      zhEntry: zhEntryName(sourceEntry),
      mergedGlossary: finalGlossary,
      untranslated: findUntranslatedKeys(baseFlat, mergedTranslations),
    );
  }
}

/// 统计「本次真正新产生的译文键数」（恒 >= 0）。
///
/// 旧实现用 `merged.length - baseTranslations.length - prefilled.length`，
/// 但「已有中文」与「词库预填」两组键会重叠，被重复扣减，导致 stats.json
/// 里的 translated 经常是负数。改用集合差，只数既非已有中文、也非词库
/// 预填、且最终确实有译文的键 —— 正对应本次走后端翻译的条目。
int countTranslatedKeys(
  Map<String, String> merged,
  Map<String, String> baseTranslations,
  Map<String, String> prefilled,
) {
  var n = 0;
  for (final k in merged.keys) {
    if (!baseTranslations.containsKey(k) && !prefilled.containsKey(k)) {
      n++;
    }
  }
  return n;
}

/// 打包本地化结果（prepare 之后直接打包，或预览后打包）
Future<LocalizeResult> packLocalization(
  String jarPath,
  LocalizationPrep prep,
  Map<String, String> mergedTranslations, {
  String? outDir,
  bool noBackup = false,
  bool mergeBackToGlossary = true,
  Map<String, String> glossary = const {},
  List<String> warnings = const [],
  JarBackupMode backupMode = JarBackupMode.copyDisabled,
  bool inPlace = false,
}) {
  return prep.pack(
    mergedTranslations,
    outDir: outDir,
    noBackup: noBackup,
    mergeBackToGlossary: mergeBackToGlossary,
    glossary: glossary,
    warnings: warnings,
    backupMode: backupMode,
    inPlace: inPlace,
  );
}

/// 读取 jar 中已有的中文（zh_cn）作为增量底子
Map<String, String> loadExistingZhInto(String jarPath, String langEntry) {
  final zhEntry = zhEntryName(langEntry);
  try {
    final entries = listAllEntries(jarPath);
    if (!entries.contains(zhEntry)) return {};
    final data = readEntry(jarPath, zhEntry);
    final parsed = parseLangBytes(
      data,
      zhEntry.endsWith('.json') || zhEntry.endsWith('.snbt'),
    );
    return parsed.flat;
  } catch (_) {
    return {};
  }
}

/// 离线翻译后端：直接用导入的翻译（无网络）
Future<(Map<String, String>, List<String>)> offlineBackend(
  Map<String, String> importedTranslations,
) {
  return Future.value((importedTranslations, const <String>[]));
}

/// OpenAI 机翻后端（带缓存）
Future<(Map<String, String>, List<String>)> openaiBackend(
  Map<String, String> flat,
  OpenAiConfig cfg,
  TranslateCache cache, {
  bool useCache = true,
  ProgressCallback? progressCb,
}) {
  return cachedTranslate(
    flat,
    cfg,
    cache,
    useCache: useCache,
    progressCb: progressCb,
  );
}

/// 一条「未翻译键」记录
class UntranslatedEntry {
  final String key;
  final String source; // 原文（英文）
  final String translation; // 当前译文（可能仍是英文/空）
  final bool isEmpty; // 译文为空
  UntranslatedEntry({
    required this.key,
    required this.source,
    required this.translation,
    required this.isEmpty,
  });
}

/// 比对英文原文与最终译文，找出仍是英文（无 CJK）或为空的键。
///
/// [sourceFlat] 英文原文扁平字典；[translations] 最终写入中文文件的译文。
/// 返回按原文排序的清单。
List<UntranslatedEntry> findUntranslatedKeys(
  Map<String, String> sourceFlat,
  Map<String, String> translations,
) {
  final result = <UntranslatedEntry>[];
  sourceFlat.forEach((k, en) {
    final tr = translations[k];
    final isEmpty = tr == null || tr.trim().isEmpty;
    if (isEmpty) {
      result.add(
        UntranslatedEntry(
          key: k,
          source: en,
          translation: tr ?? '',
          isEmpty: true,
        ),
      );
      return;
    }
    if (!hasCjk(tr)) {
      result.add(
        UntranslatedEntry(key: k, source: en, translation: tr, isEmpty: false),
      );
    }
  });
  result.sort((a, b) => a.key.compareTo(b.key));
  return result;
}
