/// OpenAI 兼容机翻后端：批量翻译 + 并发 + 占位符校验 + 缓存。
///
/// 移植自 Python 版 `mc_localizer_core.py` 的 translate_openai / _call_openai /
/// SYSTEM_PROMPT / BATCH_SIZE / cached_translate。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

import 'async_env.dart';
import 'batch_workers.dart';
import 'chat_completion.dart';
import 'placeholders.dart';
import 'token_batching.dart';
import 'translate_dedupe.dart';
import 'target_language.dart';
import 'diagnostics/translate_diagnostics.dart' show TranslateFailureCallback;

/// 默认系统提示词：要求专业 MC 本地化翻译、保留占位符、只返回 JSON。
const String defaultSystemPrompt = '''
你是一名专业的《Minecraft（我的世界）》模组(mod)本地化翻译。
任务：把给定的英文游戏词条翻译成中文（简体）。
要求：
1. 使用《Minecraft》国服/社区通用译名，例如 Crafting Table=工作台、Furnace=熔炉、Creeper=苦力怕、Zombie=僵尸、Pickaxe=镐、Redstone=红石、Enchantment=附魔、Spawn=生成、GUI=界面。
2. 【绝对不要】翻译或改动任何占位符与格式码，必须原样保留：%s、%1\$s、%d、{0}、{name}、§a §l 等 § 颜色码。
3. 保持语气符合游戏内物品/方块/成就的简洁命名风格。
4. 只返回 JSON 对象，键与输入完全一致，值为中文翻译，不要任何解释文字。''';

/// 每批发送的词条数量
const int batchSize = 40;

/// OpenAI 兼容配置
class OpenAiConfig {
  String apiKey;
  String baseUrl;
  String model;
  double temperature;
  String systemPrompt;

  /// 翻译目标语言（简体中文 / 繁體中文 / 日本語 / English），默认简中兼容老配置。
  String targetLanguage;
  int maxWorkers = 8;
  int timeoutSeconds;

  /// 多 Key 轮询池（借鉴 AiNiee）：为空时回退到 [apiKey]。
  /// 每次请求按原子计数轮换，绕单 Key 限流、提吞吐。
  List<String> apiKeys = const [];

  /// 每分钟请求上限（所有并发 worker 共享）。0 或负数表示不限速。
  /// 多 Key 场景下也可用来限速，避免触发服务商 429。
  int requestsPerMinute = 0;

  /// HTTP 429 / 5xx 的最大重试次数。0 表示不重试（原有行为）。
  int maxRetries = 2;

  /// 次模型交叉验证配置（成本翻倍但更准）。为空表示不启用。
  String verifyModel = '';
  String verifyApiKey = '';
  String verifyBaseUrl = '';

  OpenAiConfig({
    this.apiKey = '',
    this.baseUrl = 'https://api.openai.com/v1',
    this.model = 'gpt-4o-mini',
    this.temperature = 0.3,
    this.systemPrompt = defaultSystemPrompt,
    this.targetLanguage = kDefaultTargetLanguage,
    this.maxWorkers = 8,
    this.timeoutSeconds = 120,
    List<String>? apiKeys,
    this.requestsPerMinute = 0,
    this.maxRetries = 2,
    this.verifyModel = '',
    this.verifyApiKey = '',
    this.verifyBaseUrl = '',
  }) : apiKeys = apiKeys ?? const [];

  factory OpenAiConfig.fromJson(Map<String, dynamic> json) => OpenAiConfig(
    apiKey: json['apiKey'] as String? ?? '',
    baseUrl: json['baseUrl'] as String? ?? 'https://api.openai.com/v1',
    model: json['model'] as String? ?? 'gpt-4o-mini',
    temperature: (json['temperature'] as num?)?.toDouble() ?? 0.3,
    systemPrompt: json['systemPrompt'] as String? ?? defaultSystemPrompt,
    targetLanguage: normalizeTargetLanguage(
      json['targetLanguage'] as String? ?? kDefaultTargetLanguage,
    ),
    maxWorkers: (json['maxWorkers'] as int? ?? 8).clamp(1, 24),
    timeoutSeconds: json['timeoutSeconds'] as int? ?? 120,
    apiKeys: (json['apiKeys'] as List?)?.map((e) => '$e').toList(),
    requestsPerMinute: json['requestsPerMinute'] as int? ?? 0,
    maxRetries: json['maxRetries'] as int? ?? 2,
    verifyModel: json['verifyModel'] as String? ?? '',
    verifyApiKey: json['verifyApiKey'] as String? ?? '',
    verifyBaseUrl: json['verifyBaseUrl'] as String? ?? '',
  );

  Map<String, dynamic> toJson() => {
    'apiKey': apiKey,
    'baseUrl': baseUrl,
    'model': model,
    'temperature': temperature,
    'systemPrompt': systemPrompt,
    'targetLanguage': normalizeTargetLanguage(targetLanguage),
    'maxWorkers': maxWorkers,
    'timeoutSeconds': timeoutSeconds,
    'apiKeys': apiKeys,
    'requestsPerMinute': requestsPerMinute,
    'maxRetries': maxRetries,
    'verifyModel': verifyModel,
    'verifyApiKey': verifyApiKey,
    'verifyBaseUrl': verifyBaseUrl,
  };

  bool get isConfigured => apiKey.isNotEmpty;

  /// 生效的 Key 池：配了就用池，否则单 Key。
  List<String> get effectiveKeys {
    final pool = apiKeys.where((k) => k.trim().isNotEmpty).toList();
    if (pool.isNotEmpty) return pool;
    return apiKey.isNotEmpty ? [apiKey] : const [];
  }

  bool get hasDualVerify =>
      verifyModel.trim().isNotEmpty && effectiveKeys.isNotEmpty;
}

/// 并发共享的限速器：保证相邻两次请求至少间隔 `interval`，用于 RPM 限流。
/// Dart 单线程事件循环下无需加锁。rpm <= 0 时 [acquire] 立即返回。
class RateLimiter {
  final Duration interval;
  DateTime _next = DateTime.fromMillisecondsSinceEpoch(0);

  RateLimiter(int requestsPerMinute)
    : interval = requestsPerMinute > 0
          ? Duration(milliseconds: (60000 / requestsPerMinute).round())
          : Duration.zero;

  Future<void> acquire() async {
    if (interval.inMilliseconds <= 0) return;
    final now = DateTime.now();
    final wait = _next.difference(now);
    if (wait.inMilliseconds > 0) {
      await Future<void>.delayed(wait);
    }
    _next = DateTime.now().add(interval);
  }
}

/// Key 轮询计数器（Dart event loop 单线程，++/取模天然安全）。
int _keyCursor = 0;

/// 取本次请求使用的 Key（轮询池）。仅选 key 时把游标重置，方便测试。
String pickApiKey(OpenAiConfig cfg, {bool reset = false}) {
  if (reset) _keyCursor = 0;
  final keys = cfg.effectiveKeys;
  if (keys.isEmpty) return '';
  final key = keys[_keyCursor % keys.length];
  _keyCursor++;
  return key;
}

/// 单次调用 OpenAI 兼容接口
Future<String> _callOpenai(
  OpenAiConfig cfg,
  List<Map<String, String>> messages, {
  String? modelOverride,
  String? baseUrlOverride,
  String? apiKeyOverride,
  RateLimiter? limiter,
}) async {
  final effectiveBase = baseUrlOverride ?? cfg.baseUrl;
  final effectiveModel = modelOverride ?? cfg.model;
  final thinkingParams = thinkingParamsFor(
    effectiveBase,
    model: effectiveModel,
  );
  final payload = <String, dynamic>{
    'model': effectiveModel,
    'messages': messages,
    'temperature': cfg.temperature,
    'response_format': {'type': 'json_object'},
  };
  final retries = cfg.maxRetries < 0 ? 0 : cfg.maxRetries;
  http.Response? resp;
  for (var attempt = 0; attempt <= retries; attempt++) {
    await limiter?.acquire();
    final key = apiKeyOverride ?? pickApiKey(cfg);
    resp = await postChatCompletionWithThinking(
      baseUrl: effectiveBase,
      apiKey: key,
      payload: payload,
      thinkingParams: thinkingParams,
      timeout: Duration(seconds: cfg.timeoutSeconds),
    );
    // 429（限流）与 5xx（服务端临时故障）才重试；4xx 其它错误立即抛。
    final retryable = resp.statusCode == 429 || resp.statusCode >= 500;
    if (!retryable || attempt == retries) break;
    final delay = _retryDelay(resp, attempt);
    await Future<void>.delayed(delay);
  }
  if (resp!.statusCode != 200) {
    throw Exception('HTTP ${resp.statusCode}: ${chatCompletionError(resp)}');
  }
  final decoded = jsonDecode(resp.body) as Map<String, dynamic>;
  final choices = decoded['choices'] as List?;
  if (choices == null || choices.isEmpty) {
    throw Exception('响应中无 choices');
  }
  final content = (choices.first as Map)['message']?['content'];
  if (content == null) {
    throw Exception('响应中无 content');
  }
  return content.toString();
}

/// 退避时长：优先尊重 Retry-After（秒，或 HTTP 日期），否则指数退避
/// 1s / 2s / 4s… 上限 30s。
Duration _retryDelay(http.Response resp, int attempt) {
  final ra = resp.headers['retry-after'];
  if (ra != null) {
    final seconds = int.tryParse(ra.trim());
    if (seconds != null && seconds >= 0) {
      return Duration(seconds: seconds.clamp(0, 60));
    }
    final date = HttpDate.parse(ra);
    final wait = date.difference(DateTime.now().toUtc());
    if (wait.inSeconds > 0) {
      return Duration(seconds: wait.inSeconds.clamp(0, 60));
    }
  }
  final exponential = 1 << attempt; // 1,2,4,8...
  return Duration(seconds: exponential.clamp(1, 30));
}

/// 翻译进度回调
typedef ProgressCallback = void Function(int done, int total);

/// 调用 OpenAI 兼容接口批量翻译（并发数取 cfg.maxWorkers）。
/// 返回 (translations, warnings)。
Future<(Map<String, String>, List<String>)> translateOpenai(
  Map<String, String> flat,
  OpenAiConfig cfg, {
  ProgressCallback? progressCb,

  /// 上下文提示词增强：给定基础提示词与本批词条，返回增强后的 system prompt。
  /// 为空时保持原行为，便于测试与向后兼容。
  String Function(String base, List<String> batchKeys)? promptBuilder,

  /// 外部结果汇：每批译文写入此 map（而非只用内部临时 map）。
  /// 取消/暂停时内部 map 随异常丢弃，但外部 map 已保留已完成批次，
  /// 由调用方落盘后再跑即可命中缓存跳过 —— 这是断点续译的基础。
  Map<String, String>? translationsOut,
  Future<void> Function()? waitBeforeNext,

  /// 失败条目汇：批次调用失败 / 缺键 / 占位符丢失时逐条上报。
  /// 为空时保持原行为，只是 warnings 里仍有文字说明。
  TranslateFailureCallback? onFailure,
}) async {
  // 按估算 token 切批（同时受条数上限约束）：长文本会缩小批次，
  // 避免输出 JSON 超 max_tokens 被截断而整批回落原文。
  final batches = splitTokenBatches(flat);
  final translations = translationsOut ?? <String, String>{};
  final warnings = <String>[];
  // 所有 worker 共享一个限速器，RPM 是全局请求速率而非单 worker。
  final limiter = RateLimiter(cfg.requestsPerMinute);

  Future<void> worker(List<String> batch) async {
    final target = normalizeTargetLanguage(cfg.targetLanguage);
    final basePrompt = localizeSystemPrompt(cfg.systemPrompt, target);

    void recordBatchFailure(List<String> keys, String reason) {
      warnings.add(reason);
      for (final k in keys) {
        translations[k] = flat[k] ?? '';
        onFailure?.call(k, flat[k] ?? '', reason, 'batch');
      }
    }

    Future<void> translateBatch(
      List<String> keys, {
      bool timeoutRetried = false,
    }) async {
      final subset = {for (final k in keys) k: flat[k]};
      final userMsg =
          '请翻译以下词条为$target，返回 JSON：\n'
          '${const JsonEncoder.withIndent('  ').convert(subset)}';
      final systemContent = promptBuilder == null
          ? basePrompt
          : promptBuilder(basePrompt, keys);
      final messages = [
        {'role': 'system', 'content': systemContent},
        {'role': 'user', 'content': userMsg},
      ];
      Map<String, dynamic>? part;
      try {
        final content = await _callOpenai(cfg, messages, limiter: limiter);
        part = jsonDecode(content) as Map<String, dynamic>;
      } on TimeoutException catch (e) {
        // 大批次超时：自动拆半重试，避免整批 40 条一起回落原文。
        // 顺序执行两半而不是 Future.wait：如果供应商有并发上限，超时那批
        // 服务端可能仍在生成，再并发翻倍会把新请求也挤进超时死循环。
        if (keys.length > 1) {
          final mid = keys.length ~/ 2;
          await translateBatch(keys.sublist(0, mid));
          await translateBatch(keys.sublist(mid));
          return;
        }
        // 单条仍超时：有重试额度时再补一次（最多 1 次，避免长时间干等）。
        if (!timeoutRetried && cfg.maxRetries > 0) {
          await Future<void>.delayed(const Duration(seconds: 1));
          await translateBatch(keys, timeoutRetried: true);
          return;
        }
        recordBatchFailure(keys, '批次调用失败：$e');
        return;
      } catch (e) {
        recordBatchFailure(keys, '批次调用失败：$e');
        return;
      }
      for (final k in keys) {
        final zh = part[k];
        if (zh == null) {
          translations[k] = flat[k] ?? '';
          final reason = '缺少键 $k 的译文，保留原文';
          warnings.add(reason);
          onFailure?.call(k, flat[k] ?? '', reason, 'missingKey');
          continue;
        }
        final zhStr = zh.toString();
        final missing = checkTranslationKeepsPlaceholders(flat[k], zhStr);
        if (missing.isNotEmpty) {
          final reason = '键 $k 译文缺失占位符 $missing，已保留原文';
          warnings.add(reason);
          onFailure?.call(k, flat[k] ?? '', reason, 'placeholder');
          translations[k] = flat[k] ?? '';
        } else {
          translations[k] = zhStr;
        }
      }
    }

    await translateBatch(batch);
  }

  // 真 worker 消费队列：一批超时不再拖住同轮其它批次，快批次立刻补位。
  await runBatchWorkers(
    batches,
    cfg.maxWorkers,
    worker,
    onProgress: progressCb,
    waitBeforeNext: waitBeforeNext,
  );
  return (translations, warnings);
}

/// 原子写缓存文件（后台 isolate 里调用，行为与 [TranslateCache.save] 一致）。
void _writeCacheAtomic(String path, Map<String, String> data) {
  try {
    final tmp = File('$path.tmp');
    tmp.writeAsStringSync(jsonEncode(data));
    if (File(path).existsSync()) File(path).deleteSync();
    tmp.renameSync(path);
  } catch (_) {}
}

/// 把缓存 JSON 解码成 源文本→译文 映射（纯计算，可整体放进后台 isolate）。
Map<String, String> _decodeCacheJson(String raw) {
  final out = <String, String>{};
  final data = jsonDecode(raw);
  if (data is Map) {
    data.forEach((k, v) => out['$k'] = '$v');
  }
  return out;
}

/// 翻译缓存：{源文本: 译文} 持久化到 JSON 文件
class TranslateCache {
  final String path;
  final Map<String, String> _map = {};

  /// 缓存条数上限：超出后按 FIFO 丢弃最旧的条目，避免长期使用无限膨胀
  /// （每个 mod 的新词条都会 put，批次中每次进度回调还会全量写盘）。
  static const int maxEntries = 50000;

  TranslateCache(this.path) {
    _load();
  }

  TranslateCache._empty(this.path);

  /// 异步加载缓存文件：读盘走异步 IO，JSON 解析与映射构建也放后台 isolate
  /// （2.5MB 缓存主线程解码仍要几十毫秒）；构造函数同步版保留给旧入口。
  static Future<TranslateCache> loadAsync(String path) async {
    final cache = TranslateCache._empty(path);
    try {
      final f = File(path);
      String? raw;
      if (runningInFlutterTest) {
        // widget 测试的 FakeAsync zone 不投递异步 IO 完成事件，测试环境直接同步读取。
        if (f.existsSync()) raw = f.readAsStringSync();
      } else if (await f.exists()) {
        raw = await f.readAsString();
      }
      final text = raw;
      if (text != null) {
        final flat = await runCpuTask(() => _decodeCacheJson(text));
        cache._map.addAll(flat);
      }
    } catch (_) {}
    cache._trim();
    return cache;
  }

  void _load() {
    try {
      if (File(path).existsSync()) {
        final data = jsonDecode(File(path).readAsStringSync());
        if (data is Map) {
          data.forEach((k, v) => _map['$k'] = '$v');
        }
      }
    } catch (_) {}
    _trim();
  }

  void _trim() {
    if (_map.length <= maxEntries) return;
    final excess = _map.length - maxEntries;
    final keys = _map.keys.take(excess).toList();
    for (final k in keys) {
      _map.remove(k);
    }
  }

  void save() {
    _trim();
    try {
      // 原子写：先写 .tmp 再 rename，避免写盘中崩溃截断整个缓存文件。
      final tmp = File('$path.tmp');
      tmp.writeAsStringSync(jsonEncode(_map));
      if (File(path).existsSync()) File(path).deleteSync();
      tmp.renameSync(path);
    } catch (_) {}
  }

  Future<void>? _saveChain;
  bool _saveQueued = false;

  /// 请求一次后台落盘：把缓存快照交给后台 isolate 写。
  ///
  /// 旧实现在每个批次完成的进度回调里同步写一次全量 JSON（上限 5 万条），
  /// 一边翻译一边把主 isolate 反复卡住几十到上百毫秒，用户切页时窗口就
  /// 「未响应」。这里合并短时间内的多次请求：后台写盘期间再有请求只置脏，
  /// 写完自动补一次最新快照；顺序由单条链保证，不会互相覆盖临时文件。
  void scheduleSave() {
    _saveQueued = true;
    _saveChain ??= _drainSaves();
  }

  Future<void> _drainSaves() async {
    // 先让出当前同步栈：调用点通常在进度回调里，不必立刻抢主线程。
    await Future<void>.delayed(Duration.zero);
    try {
      while (_saveQueued) {
        _saveQueued = false;
        _trim();
        final snapshot = Map<String, String>.from(_map);
        try {
          // 必须先把路径取成局部变量：闭包若直接引用实例字段 path，
          // 会把整个 TranslateCache（含 _saveChain Future）一起捕获，
          // Isolate.run 发送闭包时因 Future 不可跨 isolate 而失败，
          // 导致后台定时落盘静默失效、中途重跑无法续译。
          final outPath = path;
          await runCpuTask(() => _writeCacheAtomic(outPath, snapshot));
        } catch (_) {
          // 缓存只是加速手段：写失败不影响翻译主流程。
        }
      }
    } finally {
      _saveChain = null;
    }
  }

  /// 后台写盘并等待完成：语义等同 [save]，但不在主 isolate 编码/写文件。
  Future<void> saveAsync() async {
    _trim();
    final snapshot = Map<String, String>.from(_map);
    // 先等在途的合并写盘结束，避免两个 isolate 同时写同一个 .tmp 文件。
    final pending = _saveChain;
    if (pending != null) await pending;
    final outPath = path;
    await runCpuTask(() => _writeCacheAtomic(outPath, snapshot));
  }

  String? get(String src) => _map[src];
  void put(String src, String zh) {
    _map[src] = zh;
  }

  /// 当前缓存条数（测试/诊断用）。
  int get length => _map.length;
}

/// 带缓存的翻译：命中的键直接取缓存，未命中的**按源文本去重**后走 backend 并回填。
Future<(Map<String, String>, List<String>)> cachedTranslate(
  Map<String, String> flat,
  OpenAiConfig cfg,
  TranslateCache cache, {
  bool useCache = true,
  ProgressCallback? progressCb,
  String Function(String base, List<String> batchKeys)? promptBuilder,
  Future<void> Function()? waitBeforeNext,
  TranslateFailureCallback? onFailure,
}) async {
  if (!useCache) {
    return translateOpenai(
      flat,
      cfg,
      progressCb: progressCb,
      promptBuilder: promptBuilder,
      waitBeforeNext: waitBeforeNext,
      onFailure: onFailure,
    );
  }
  // 先按「源文本」命中缓存（而不是按键，因为键因 mod 而异）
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
    return (hitFlat, <String>[]);
  }
  // 同文案只请求一次：Yes / Enabled / %s 之类重复词不再反复消耗模型额度。
  final deduped = dedupeBySource(missFlat);
  // 用外部 sink 承接已完成批次，取消/暂停时这些结果不会丢失。
  final liveResults = <String, String>{};
  var lastFlushed = 0;
  final (dedupedTr, warnings) = await translateOpenai(
    deduped.flat,
    cfg,
    progressCb: (done, total) {
      // 每批完成即把 sink 里的新结果落盘一次（去重文案少时开销可忽略），
      // 这样中途取消后重跑能命中缓存跳过已译词条 —— 断点续译。
      if (liveResults.length > lastFlushed) {
        liveResults.forEach((rep, zh) {
          final en = deduped.flat[rep];
          if (en != null && zh.isNotEmpty && zh != en) cache.put(en, zh);
        });
        cache.scheduleSave();
        lastFlushed = liveResults.length;
      }
      progressCb?.call(done, total);
    },
    promptBuilder: promptBuilder,
    translationsOut: liveResults,
    waitBeforeNext: waitBeforeNext,
    onFailure: onFailure,
  );
  // 回填缓存（键是代表键，缓存仍按源文本存）
  dedupedTr.forEach((rep, zh) {
    final en = deduped.flat[rep];
    if (en != null && zh.isNotEmpty && zh != en) {
      cache.put(en, zh);
    }
  });
  await cache.saveAsync();
  final missTr = expandDedupedTranslations(dedupedTr, deduped);
  return ({...hitFlat, ...missTr}, warnings);
}
