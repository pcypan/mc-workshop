/// 单 jar 汉化流程编排：提取 → 解析 → 预填 → 翻译 → 写回 → 重打包。
///
/// 移植自 Python 版 `mc_mod_localizer.py` 的单文件汉化逻辑 + `mc_localizer_core.py`
/// 的核心函数，串成一个可独立调用的完整流程（供 UI 层调用）。
library;

import 'dart:async';
import 'dart:isolate';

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
  // 解压 + 解析 + 词库预填放后台 isolate：单个大包几十到上百毫秒，
  // 不能占着主线程（否则汉化时切页会「未响应」）。
  final outcome = await prepareLocalizationInIsolate(
    jarPath,
    glossary: glossary,
    useFuzzy: useFuzzy,
    termTypes: termTypes,
  );
  if (outcome.preps.isEmpty) {
    final msg = (outcome.error ?? '解析失败').replaceFirst(
      RegExp(r'^Exception:\s*'),
      '',
    );
    throw Exception(msg);
  }
  // 多命名空间 JAR 的全部目标共用一次翻译调用（在线标准词典 + 后端）。
  final translated = await translateLocalizationTargets(
    outcome.preps,
    backend: backend,
    useOnlineDict: useOnlineDict,
  );
  return packLocalizationTargets(
    jarPath,
    outcome.preps,
    translated.mergedByPrep,
    outDir: outDir,
    noBackup: noBackup,
    // 明确透传：把「生效词库」作为回填排除底子（否则 delta 会把内置词
    // 与用户已有词误当新词），并尊重用户的 mergeBack 开关。
    glossary: glossary,
    mergeBackToGlossary: mergeBackToGlossary,
    warnings: [...outcome.warnings, ...translated.warnings],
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
  String? sourceEntry,
}) {
  // 1. 找语言文件，选英文源
  final reader = JarReader.open(jarPath);
  final langFiles = reader.langFiles();
  if (langFiles.isEmpty) {
    throw Exception('jar 中未找到语言文件（assets/*/lang/）');
  }
  final selectedSource = sourceEntry ?? selectPrimaryLangSource(langFiles);
  if (!langFiles.contains(selectedSource)) {
    throw ArgumentError.value(selectedSource, 'sourceEntry', '不是 JAR 内的语言文件');
  }
  return _prepareFromReader(
    reader,
    selectedSource,
    glossary: glossary,
    useFuzzy: useFuzzy,
    termTypes: termTypes,
  );
}

/// 在已解压的 [JarReader] 上解析一个语言目标。
///
/// 供多命名空间共享同一次 zip 解码（旧实现每个目标都重新打开并解压整包）。
LocalizationPrep _prepareFromReader(
  JarReader reader,
  String selectedSource, {
  Map<String, String> glossary = const {},
  bool useFuzzy = true,
  Set<GlossaryTermType>? termTypes,
}) {
  // 2. 解析源语言
  final srcBytes = reader.readEntryOrNull(selectedSource);
  if (srcBytes == null) {
    throw Exception('jar 中找不到条目: $selectedSource');
  }
  // .snbt（1.20.4+）是 JSON 兼容结构，复用 JSON 解析即可。
  final isJson =
      selectedSource.endsWith('.json') || selectedSource.endsWith('.snbt');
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
  final existingZh = _loadExistingZhFromReader(reader, selectedSource);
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
    jarPath: reader.jarPath,
    sourceEntry: selectedSource,
    meta: parsed.meta,
    baseFlat: baseFlat,
    baseTranslations: baseTranslations,
    prefilled: prefilled,
    remaining: remaining,
    extraZh: extraZh,
  );
}

/// 选择单个语言目标使用的英文源文件。
///
/// 优先 en_us；没有时使用第一个 en_* 变体；再退化为扫描到的第一个语言文件。
String selectPrimaryLangSource(List<String> langFiles) {
  String? enFallback;
  for (final f in langFiles) {
    final code = getLangCode(f).toLowerCase();
    if (code == 'en_us') return f;
    enFallback ??= code.startsWith('en_') ? f : null;
  }
  return enFallback ?? langFiles.first;
}

/// 选择一个 JAR 内需要分别处理的全部英文语言目标。
///
/// 有些 Mod 会把多个 modid/命名空间打进同一个 JAR（例如 Xaero 同时携带
/// `xaerominimap` 与 `xaerobetterpvp`）。这些目录会生成不同的 zh_cn 文件，
/// 不能只取排序后的第一个 en_us，否则其余命名空间会整体漏译。
///
/// 同一 `lang` 目录下若遗留 `.json` / `.lang` 等多个英文变体，仍只选一个主
/// 源文件，避免重复生成同一个命名空间的资源包条目。
List<String> selectLangSources(List<String> langFiles) {
  final byDirectory = <String, List<String>>{};
  for (final file in langFiles) {
    byDirectory.putIfAbsent(langDirectoryOfEntry(file), () => []).add(file);
  }

  final targets = <String>[];
  for (final files in byDirectory.values) {
    final english = files.where((f) {
      final code = getLangCode(f).toLowerCase();
      return code == 'en_us' || code.startsWith('en_');
    }).toList();
    if (english.isNotEmpty) {
      targets.add(selectPrimaryLangSource(english));
    }
  }

  if (targets.isEmpty) return [selectPrimaryLangSource(langFiles)];
  targets.sort();
  return targets;
}

/// 一个 JAR 多语言目标的解析结果：解析出的 [preps] 与次要目标失败告警。
typedef LocalizationTargetsResult = ({
  List<LocalizationPrep> preps,
  List<String> warnings,
});

/// 解析一个 JAR 内的全部语言命名空间；单个次要目标损坏时不影响其他目标，
/// 但会记一条告警（[LocalizationTargetsResult.warnings]），不再静默跳过。
///
/// 所有目标共享同一个 [JarReader]：zip 只解压一次，不再按命名空间重复解码。
LocalizationTargetsResult prepareLocalizationTargets(
  String jarPath, {
  Map<String, String> glossary = const {},
  bool useFuzzy = true,
  Set<GlossaryTermType>? termTypes,
}) {
  final reader = JarReader.open(jarPath);
  final langFiles = reader.langFiles();
  if (langFiles.isEmpty) {
    throw Exception('jar 中未找到语言文件（assets/*/lang/）');
  }

  final targets = selectLangSources(langFiles);
  final preps = <LocalizationPrep>[];
  final warnings = <String>[];
  Object? firstError;
  StackTrace? firstStack;

  for (final target in targets) {
    try {
      preps.add(
        _prepareFromReader(
          reader,
          target,
          glossary: glossary,
          useFuzzy: useFuzzy,
          termTypes: termTypes,
        ),
      );
    } catch (e, st) {
      firstError ??= e;
      firstStack ??= st;
      if (targets.length > 1) {
        final name = langNamespaceOfEntry(target) ?? target;
        final reason = '$e'.replaceFirst(RegExp(r'^Exception:\s*'), '');
        warnings.add('$name 语言目标解析失败，已跳过：$reason');
      }
    }
  }

  if (preps.isEmpty) {
    Error.throwWithStackTrace(
      firstError ?? Exception('语言文件为空或无法解析'),
      firstStack ?? StackTrace.current,
    );
  }
  return (preps: preps, warnings: warnings);
}

/// 后台解析一个 JAR 的结果（纯数据，可跨 isolate 传递）。
///
/// 失败时带错误文案（与旧实现 `catch (e)` 的 `'$e'` 一致），不抛异常，
/// 方便批量扫描时「单个坏包不影响整批」。
class PrepOutcome {
  final List<LocalizationPrep> preps;

  /// 次要语言目标解析失败等非致命告警（成功的条目照常处理）。
  final List<String> warnings;
  final String? error;

  const PrepOutcome._(this.preps, this.error, [this.warnings = const []]);

  factory PrepOutcome.ok(LocalizationPrep prep) => PrepOutcome._([prep], null);

  factory PrepOutcome.okMany(
    List<LocalizationPrep> preps, {
    List<String> warnings = const [],
  }) => PrepOutcome._(preps, null, warnings);

  const PrepOutcome.failed(String error) : this._(const [], error);

  LocalizationPrep? get prep => preps.isEmpty ? null : preps.first;
}

/// 在后台 isolate 里解析单个 JAR（解压 + 解析 + 词库预填）。
///
/// 单个大 JAR 的解压/解析要几十到上百毫秒，放主线程会卡掉一帧以上。
Future<PrepOutcome> prepareLocalizationInIsolate(
  String jarPath, {
  Map<String, String> glossary = const {},
  bool useFuzzy = true,
  Set<GlossaryTermType>? termTypes,
}) {
  return Isolate.run(
    () => _prepareOutcome(
      jarPath,
      glossary: glossary,
      useFuzzy: useFuzzy,
      termTypes: termTypes,
    ),
  );
}

/// 后台 isolate 内实际执行的解析：捕获异常转成 [PrepOutcome]。
PrepOutcome _prepareOutcome(
  String jarPath, {
  Map<String, String> glossary = const {},
  bool useFuzzy = true,
  Set<GlossaryTermType>? termTypes,
}) {
  try {
    final r = prepareLocalizationTargets(
      jarPath,
      glossary: glossary,
      useFuzzy: useFuzzy,
      termTypes: termTypes,
    );
    return PrepOutcome.okMany(r.preps, warnings: r.warnings);
  } catch (e) {
    return PrepOutcome.failed('$e');
  }
}

/// 在后台 isolate 里连续解析一批 JAR。
///
/// 词库只发送一次（实测 62 万条约 85ms），之后每个 JAR 只传路径、只回传结果，
/// 模糊索引也在这个 worker isolate 里只建一次；主线程全程只收进度和结果。
/// 返回顺序与 [jarPaths] 一致。
Future<List<PrepOutcome>> prepareLocalizationsInIsolate(
  List<String> jarPaths, {
  Map<String, String> glossary = const {},
  bool useFuzzy = true,
  Set<GlossaryTermType>? termTypes,
  void Function(int done, int total)? progressCb,
}) async {
  if (jarPaths.isEmpty) return const [];
  final port = ReceivePort();
  final sub = port.listen((msg) {
    if (msg is List && msg.length == 2) {
      progressCb?.call(msg[0] as int, msg[1] as int);
    }
  });
  final send = port.sendPort;
  try {
    return await _prepareOutcomesInIsolate(
      jarPaths,
      glossary,
      useFuzzy,
      termTypes,
      send,
    );
  } finally {
    await sub.cancel();
    port.close();
  }
}

/// 顶层入口：只捕获可发送的参数，避免把 UI 的 progressCb 闭包/State 上下文
/// 一并带进 isolate（否则会报 "object is unsendable"）。
Future<List<PrepOutcome>> _prepareOutcomesInIsolate(
  List<String> jarPaths,
  Map<String, String> glossary,
  bool useFuzzy,
  Set<GlossaryTermType>? termTypes,
  SendPort send,
) {
  return Isolate.run(() {
    final out = <PrepOutcome>[];
    for (final jar in jarPaths) {
      out.add(
        _prepareOutcome(
          jar,
          glossary: glossary,
          useFuzzy: useFuzzy,
          termTypes: termTypes,
        ),
      );
      send.send([out.length, jarPaths.length]);
    }
    return out;
  });
}

/// 后台 worker isolate 的主循环：每解析一个包前后各回报一次主线程。
///
/// 只发消息，不读主线程状态；取消由主线程直接 kill 本 isolate 完成。
void _prepWorkerMain(List<Object?> args) {
  final send = args[0] as SendPort;
  final jars = (args[1] as List).cast<String>();
  final glossary = args[2] as Map<String, String>;
  final useFuzzy = args[3] as bool;
  final termTypes = args[4] as Set<GlossaryTermType>?;
  for (var i = 0; i < jars.length; i++) {
    send.send(['start', i]);
    send.send([
      'result',
      i,
      _prepareOutcome(
        jars[i],
        glossary: glossary,
        useFuzzy: useFuzzy,
        termTypes: termTypes,
      ),
    ]);
  }
  send.send(['done']);
}

/// 在后台 isolate 里逐包解析，支持取消与「开始解析某个包」的回调。
///
/// 与 [prepareLocalizationsInIsolate] 的区别：
/// - 每解析完一个包就立刻回报，主线程可以即时检查 [isCancelled]；
/// - 取消时直接 `Isolate.kill(immediate)`，正在排队的包不会再占用 CPU；
/// - [onStart] 在某个包开始解析前回调（主线程上），供 UI 标记「处理中」。
///
/// 返回与 [jarPaths] 等长的列表：已解析的位置是 [PrepOutcome]，取消后未解析
/// 的位置保持 null。取消的检查时机与旧同步循环一致：开始解析某个包之前
/// （[onStart] 之后、真正解析之前）以及上一个包完成之后。
Future<List<PrepOutcome?>> prepareLocalizationsProgressively(
  List<String> jarPaths, {
  required Map<String, String> glossary,
  bool useFuzzy = true,
  Set<GlossaryTermType>? termTypes,
  bool Function()? isCancelled,
  void Function(int index, String jarPath)? onStart,
}) async {
  final results = List<PrepOutcome?>.filled(jarPaths.length, null);
  if (jarPaths.isEmpty) return results;
  if (isCancelled?.call() ?? false) return results;

  final events = ReceivePort();
  final done = Completer<void>();
  Isolate? iso;
  var stopped = false;

  void stop() {
    if (stopped) return;
    stopped = true;
    try {
      iso?.kill(priority: Isolate.immediate);
    } catch (_) {}
    if (!done.isCompleted) done.complete();
  }

  final sub = events.listen((msg) {
    if (stopped || msg is! List || msg.isEmpty) return;
    switch (msg[0]) {
      case 'start':
        final i = msg[1] as int;
        if (isCancelled?.call() ?? false) {
          stop();
          return;
        }
        onStart?.call(i, jarPaths[i]);
        break;
      case 'result':
        final i = msg[1] as int;
        results[i] = msg[2] as PrepOutcome;
        if (isCancelled?.call() ?? false) {
          stop();
          return;
        }
        if (i == jarPaths.length - 1) {
          if (!done.isCompleted) done.complete();
        }
        break;
      case 'done':
        if (!done.isCompleted) done.complete();
        break;
    }
  });

  try {
    iso = await Isolate.spawn(_prepWorkerMain, [
      events.sendPort,
      jarPaths,
      glossary,
      useFuzzy,
      termTypes,
    ]);
    await done.future;
  } finally {
    if (iso != null) {
      try {
        iso.kill(priority: Isolate.immediate);
      } catch (_) {}
    }
    await sub.cancel();
    events.close();
  }
  return results;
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

/// 多个语言目标的翻译结果。
class TargetsTranslation {
  /// 与 preps 等长：每个目标的完整译文（已有中文 + 词库预填 + 标准词典 + 机翻）。
  final List<Map<String, String>> mergedByPrep;
  final List<String> warnings;

  const TargetsTranslation(this.mergedByPrep, this.warnings);
}

/// 为同一 JAR 的全部语言目标翻译剩余条目，后端只调用一次。
///
/// - 单目标：行为与旧版完全一致（[LocalizationPrep.remaining] 原样交给后端）。
/// - 多目标：不同命名空间可能有同名键但原文不同，按源文本去重并用代表键
///   （撞键时加 `#2` 后缀）发起请求，再按目标拆回，避免译文串写。
/// - [useOnlineDict] 为 true 时先查一次社区标准词典（与旧单文件流程一致）。
Future<TargetsTranslation> translateLocalizationTargets(
  List<LocalizationPrep> preps, {
  required Future<(Map<String, String>, List<String>)> Function(
    Map<String, String>,
  )
  backend,
  bool useOnlineDict = true,
}) async {
  if (preps.isEmpty) return const TargetsTranslation([], []);

  if (preps.length == 1) {
    final prep = preps.first;
    // 在线标准译文：本地词库未命中的 remaining 先查一次社区标准词典，
    // 命中（含中文的标准译文）直接当预填结果，不再消耗 LLM token。
    // 网络失败 / 超时 / 无结果时 queryStandardTranslations 返回空表，
    // 静默降级到 backend —— 绝不影响汉化主流程。
    var remaining = prep.remaining;
    final prefilled = <String, String>{...prep.prefilled};
    if (useOnlineDict && remaining.isNotEmpty) {
      final std = await queryStandardTranslations(remaining);
      if (std.isNotEmpty) {
        remaining = Map<String, String>.from(remaining)
          ..removeWhere((k, _) => std.containsKey(k));
        prefilled.addAll(std);
      }
    }
    final (tr, warnings) = await backend(remaining);
    return TargetsTranslation([
      {...prep.baseTranslations, ...prefilled, ...tr},
    ], warnings);
  }

  // —— 多目标：源文本去重 + 代表键避让，避免不同命名空间同名键串写 ——
  final byText = <String, String>{}; // 源文本 -> 代表键
  final globalFlat = <String, String>{}; // 代表键 -> 源文本
  final targets = <String, List<(int prepIndex, String key)>>{};
  final used = <String>{};

  for (var i = 0; i < preps.length; i++) {
    preps[i].remaining.forEach((k, en) {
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
      targets.putIfAbsent(rep, () => []).add((i, k));
    });
  }

  // 在线标准词典：整批代表键只查一次，命中的不再交给后端。
  final stdHits = <int, Map<String, String>>{};
  var pending = Map<String, String>.from(globalFlat);
  if (useOnlineDict && pending.isNotEmpty) {
    final std = await queryStandardTranslations(pending);
    if (std.isNotEmpty) {
      targets.forEach((rep, ts) {
        final zh = std[rep];
        if (zh == null) return;
        for (final (i, k) in ts) {
          stdHits.putIfAbsent(i, () => {})[k] = zh;
        }
        pending.remove(rep);
      });
    }
  }

  final (tr, warnings) = await backend(pending);

  final merged = [
    for (final p in preps)
      <String, String>{...p.baseTranslations, ...p.prefilled},
  ];
  stdHits.forEach((i, hits) => merged[i].addAll(hits));
  targets.forEach((rep, ts) {
    final zh = tr[rep];
    if (zh == null) return; // 后端漏返：保留原文（不写入译文表），与单目标一致
    for (final (i, k) in ts) {
      merged[i][k] = zh;
    }
  });
  return TargetsTranslation(merged, warnings);
}

/// 打包多个语言目标的译文（同一个 JAR 的多个命名空间）。
///
/// 一次重打包写入全部 zh 文件：旧实现若按目标逐份打包，每份都从原 jar 重建，
/// 后写的会把先写的语言文件覆盖掉；就地模式还会重复触碰备份。
Future<LocalizeResult> packLocalizationTargets(
  String jarPath,
  List<LocalizationPrep> preps,
  List<Map<String, String>> mergedByPrep, {
  String? outDir,
  bool noBackup = false,
  bool mergeBackToGlossary = true,
  Map<String, String> glossary = const {},
  List<String> warnings = const [],
  JarBackupMode backupMode = JarBackupMode.copyDisabled,
  bool inPlace = false,
}) async {
  if (preps.isEmpty || preps.length != mergedByPrep.length) {
    throw ArgumentError('语言目标与译文数量不一致');
  }
  if (preps.length == 1) {
    return packLocalization(
      jarPath,
      preps.first,
      mergedByPrep.first,
      outDir: outDir,
      noBackup: noBackup,
      mergeBackToGlossary: mergeBackToGlossary,
      glossary: glossary,
      warnings: warnings,
      backupMode: backupMode,
      inPlace: inPlace,
    );
  }

  final zhEntries = <String, List<int>>{};
  final zhNames = <String>[];
  for (var i = 0; i < preps.length; i++) {
    final prep = preps[i];
    final zhName = zhEntryName(prep.sourceEntry);
    zhNames.add(zhName);
    zhEntries[prep.sourceEntry] = serializeLangZh(
      prep.baseFlat,
      prep.meta,
      mergedByPrep[i],
      extra: prep.extraZh,
    );
  }

  final result = await repackJarMultiAsync(
    jarPath,
    zhEntries,
    outDir: outDir,
    noBackup: noBackup,
    backupMode: backupMode,
    inPlace: inPlace,
  );

  var totalKeys = 0;
  var prefilledKeys = 0;
  var translatedKeys = 0;
  final untranslated = <UntranslatedEntry>[];
  Map<String, String>? finalGlossary;
  for (var i = 0; i < preps.length; i++) {
    final prep = preps[i];
    final merged = mergedByPrep[i];
    totalKeys += prep.baseFlat.length;
    prefilledKeys += prep.prefilled.length;
    translatedKeys += countTranslatedKeys(
      merged,
      prep.baseTranslations,
      prep.prefilled,
    );
    untranslated.addAll(findUntranslatedKeys(prep.baseFlat, merged));
    if (mergeBackToGlossary) {
      final delta = mergeTranslationsIntoGlossary(
        {...glossary, ...?finalGlossary},
        prep.baseFlat,
        merged,
      );
      (finalGlossary ??= <String, String>{}).addAll(delta);
    }
  }

  final zhEntryText = zhNames.join(',');
  if (result.skippedSigned) {
    // 签名 jar：不改写，语言文件交给汉化资源包，告警与单目标口径一致。
    return LocalizeResult(
      outPath: result.outPath,
      signed: true,
      signedSkipped: true,
      totalKeys: totalKeys,
      prefilledKeys: prefilledKeys,
      translatedKeys: translatedKeys,
      warnings1: [
        ...warnings,
        if (result.skipReason != null) result.skipReason!,
      ],
      sourceLangEntry: preps.first.sourceEntry,
      zhEntry: zhEntryText,
      untranslated: untranslated,
    );
  }
  return LocalizeResult(
    outPath: result.outPath,
    backupPath: result.backupPath,
    signed: result.signed,
    totalKeys: totalKeys,
    prefilledKeys: prefilledKeys,
    translatedKeys: translatedKeys,
    warnings1: [
      ...warnings,
      if (result.backupWarning != null) result.backupWarning!,
    ],
    sourceLangEntry: preps.first.sourceEntry,
    zhEntry: zhEntryText,
    mergedGlossary: finalGlossary,
    untranslated: untranslated,
  );
}

/// 读取 jar 中已有的中文（zh_cn）作为增量底子
Map<String, String> loadExistingZhInto(String jarPath, String langEntry) {
  try {
    return _loadExistingZhFromReader(JarReader.open(jarPath), langEntry);
  } catch (_) {
    return {};
  }
}

/// 在已解压的 [JarReader] 上读取某个语言目标既有 zh_cn（不重复解码 zip）。
Map<String, String> _loadExistingZhFromReader(
  JarReader reader,
  String langEntry,
) {
  final zhEntry = zhEntryName(langEntry);
  try {
    final data = reader.readEntryOrNull(zhEntry);
    if (data == null) return {};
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
