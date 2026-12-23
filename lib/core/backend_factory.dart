/// 后端工厂：根据 EngineConfig 组装翻译后端函数。
///
/// 供 single_file_tab / batch_tab 调用，统一走引擎抽象层。
/// 对应 Python 版 backend 选择逻辑（openai/ollama/baidu/deepl/free）。
library;

import 'engines.dart';
import 'openai_translate.dart' hide ProgressCallback, defaultSystemPrompt;
import 'translate_dedupe.dart';
import 'diagnostics/translate_diagnostics.dart' show TranslateFailureCallback;

/// 后端标识（与 Python 版 config["backend"] 对应）
enum BackendKind { openai, ollama, baidu, deepl, freeOnline }

/// 把 BackendKind 字符串化（用于持久化）
String backendKindName(BackendKind b) => switch (b) {
  BackendKind.openai => 'openai',
  BackendKind.ollama => 'ollama',
  BackendKind.baidu => 'baidu',
  BackendKind.deepl => 'deepl',
  BackendKind.freeOnline => 'free',
};

/// 从字符串解析 BackendKind（默认 free）
BackendKind backendKindFromName(String? s) => switch (s) {
  'openai' => BackendKind.openai,
  'ollama' => BackendKind.ollama,
  'baidu' => BackendKind.baidu,
  'deepl' => BackendKind.deepl,
  _ => BackendKind.freeOnline,
};

/// 根据后端标识与配置创建引擎实例。
TranslateEngine buildEngine(BackendKind kind, EngineConfig cfg) =>
    switch (kind) {
      BackendKind.openai => OpenAIEngine(cfg),
      BackendKind.ollama => OllamaEngine(cfg),
      BackendKind.baidu => BaiduEngine(cfg),
      BackendKind.deepl => DeepLEngine(cfg),
      BackendKind.freeOnline => FreeOnlineEngine(cfg),
    };

/// 通用翻译缓存包装（豆包第三次复测）：按「源文本」命中，未命中的**按源文本
/// 去重**后交给任意引擎翻译并回填。让免费后端（MyMemory / 免费聚合 / Google /
/// 百度 / DeepL / Ollama）也能复用缓存 —— 批量处理多个 mod 时通用词只请求一次。
/// OpenAI 走 `cachedTranslate`，同样已接入去重与 worker 消费队列。
Future<(Map<String, String>, List<String>)> cachedEngineTranslate(
  Map<String, String> flat,
  TranslateEngine engine,
  TranslateCache cache, {
  ProgressCallback? progressCb,
  TranslateFailureCallback? onFailure,
}) async {
  final hitFlat = <String, String>{};
  final missFlat = <String, String>{};
  flat.forEach((k, en) {
    final zh = cache.get(en);
    if (zh != null && zh.isNotEmpty) {
      hitFlat[k] = zh;
    } else {
      missFlat[k] = en;
    }
  });
  if (missFlat.isEmpty) {
    progressCb?.call(flat.length, flat.length);
    return (hitFlat, <String>[]);
  }
  // 同文案只请求一次；展开时把译文回填到所有重复键。
  final deduped = dedupeBySource(missFlat);
  final (dedupedTr, warnings) = await engine.translate(
    deduped.flat,
    progressCb: (done, total) {
      // 把「未命中部分」的进度映射回整体进度，ETA 不会因命中偏多而停住。
      progressCb?.call(hitFlat.length + done, flat.length);
    },
  );
  dedupedTr.forEach((rep, zh) {
    final en = deduped.flat[rep];
    // 引擎失败时会回填原文（zh == en），不把失败结果写进缓存。
    if (en != null && zh.isNotEmpty && zh != en) {
      cache.put(en, zh);
    }
  });
  await cache.saveAsync();
  final missTr = expandDedupedTranslations(dedupedTr, deduped);
  _emitEngineFailures(deduped.flat, dedupedTr, warnings, onFailure);
  return ({...hitFlat, ...missTr}, warnings);
}

/// 免费引擎没有结构化的失败回调，只能从 warnings + 「返回原文」反推。
/// 只在 warnings 非空时上报，避免把正常的同形译文（OK/数字）误判为失败。
void _emitEngineFailures(
  Map<String, String> flat,
  Map<String, String> translated,
  List<String> warnings,
  TranslateFailureCallback? onFailure,
) {
  if (onFailure == null || warnings.isEmpty) return;
  final reason = warnings.join('；');
  flat.forEach((key, source) {
    final zh = translated[key];
    if (zh == null || zh == source) {
      onFailure(key, source, reason, 'engine');
    }
  });
}

/// 把引擎实例包装成 localizer 需要的 backend 函数。
/// [cache] 为可选翻译缓存（仅 openai 后端使用，用于跨 mod 去重）。
Future<(Map<String, String>, List<String>)> Function(Map<String, String>)
engineToBackend(
  TranslateEngine engine,
  EngineConfig cfg, {
  TranslateCache? cache,
  ProgressCallback? progressCb,
  bool useCache = true,
  List<String> apiKeys = const [],
  String verifyModel = '',
  String verifyApiKey = '',
  String verifyBaseUrl = '',
  String Function(String base, List<String> batchKeys)? promptBuilder,
  Future<void> Function()? waitBeforeNext,
  TranslateFailureCallback? onFailure,
}) {
  // OpenAI 走带缓存路径；其余直接调引擎。
  if (engine is OpenAIEngine) {
    final c = cache ?? TranslateCache(''); // 无缓存时传入空缓存（不开持久化）
    return (flat) => cachedTranslate(
      flat,
      OpenAiConfig(
        apiKey: cfg.apiKey,
        baseUrl: cfg.baseUrl,
        model: cfg.model,
        temperature: cfg.temperature,
        systemPrompt: cfg.systemPrompt,
        targetLanguage: cfg.targetLanguage,
        maxWorkers: cfg.maxWorkers,
        timeoutSeconds: cfg.timeoutSeconds,
        requestsPerMinute: cfg.requestsPerMinute,
        maxRetries: cfg.maxRetries,
        apiKeys: apiKeys,
        verifyModel: verifyModel,
        verifyApiKey: verifyApiKey,
        verifyBaseUrl: verifyBaseUrl,
      ),
      c,
      useCache: useCache && cache != null,
      progressCb: progressCb,
      promptBuilder: promptBuilder,
      waitBeforeNext: waitBeforeNext,
      onFailure: onFailure,
    );
  }
  // 其余引擎统一挂缓存层：命中的键直接返回，未命中才真正发请求。
  if (useCache && cache != null) {
    return (flat) => cachedEngineTranslate(
      flat,
      engine,
      cache,
      progressCb: progressCb,
      onFailure: onFailure,
    );
  }
  return (flat) async {
    final result = await engine.translate(flat, progressCb: progressCb);
    _emitEngineFailures(flat, result.$1, result.$2, onFailure);
    return result;
  };
}
