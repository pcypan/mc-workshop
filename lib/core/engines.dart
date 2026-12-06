/// 翻译引擎抽象：统一各后端（OpenAI / Ollama / 百度 / DeepL / Edge /
/// Google / MyMemory / 免费聚合）的调用接口与进度回调。
///
/// 移植自 Python 版 mc_localizer_core.py 的 translate_* 系列函数。
library;

import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;

import 'batch_workers.dart';
import 'mixed_lang.dart';
import 'placeholders.dart';
import 'target_language.dart';
import 'token_batching.dart';

/// 进度回调：已完成条目数 / 总数
typedef ProgressCallback = void Function(int done, int total);

/// 免费额度耗尽的统一用户指引：告诉用户不是软件坏了，以及怎么解决。
/// 出现在 entry.warnings 里，用户能直接照做。
const String quotaExceededHint =
    '免费额度已用尽（软件正常，未翻译的已保留英文原文）。'
    '解决：设置页 →「MyMemory 邮箱」填任意邮箱并保存，日额度从 5,000 提升到 50,000 字符（10 倍）。';

/// 引擎标识
enum TranslateEngineKind {
  openai,
  ollama,
  baidu,
  deepl,
  msEdge,
  google,
  myMemory,
  freeOnline,
}

/// 翻译引擎的统一接口
abstract class TranslateEngine {
  TranslateEngineKind get kind;
  String get name;

  /// 翻译 flat（扁平 {键: 原文}），返回 (译文, 警告列表)。
  Future<(Map<String, String>, List<String>)> translate(
    Map<String, String> flat, {
    ProgressCallback? progressCb,
  });

  /// 是否已配置（如 API Key 是否填写）。用于 UI 禁用未配置的后端。
  bool get isConfigured;

  /// 后端配置说明（显示在设置页）。
  String get configHint;
}

/// 各类引擎的配置模型（持久化到 config.json）
class EngineConfig {
  EngineConfig();

  // OpenAI
  String apiKey = '';
  String baseUrl = 'https://api.openai.com/v1';
  String model = 'gpt-4o-mini';
  double temperature = 0.3;
  // Ollama
  String ollamaHost = 'http://127.0.0.1:11434';
  String ollamaModel = 'qwen2.5:7b';
  // 百度
  String baiduAppid = '';
  String baiduSecret = '';
  // DeepL
  String deeplKey = '';
  bool deeplFree = true;
  // MyMemory
  String myMemoryEmail = '';
  // 通用
  int timeoutSeconds = 120;
  int maxWorkers = 1;
  String systemPrompt = defaultSystemPrompt;
  /// 翻译目标语言（简体中文 / 繁體中文 / 日本語 / English），默认简中兼容老配置。
  String targetLanguage = kDefaultTargetLanguage;
  // OpenAI 兼容：每分钟请求上限（0=不限速）与 429/5xx 重试次数
  int requestsPerMinute = 0;
  int maxRetries = 2;
  // 免费引擎开关
  bool useMyMemory = true;
  bool useMsEdge = false;
  bool useGoogle = false;

  Map<String, dynamic> toJson() => {
    'apiKey': apiKey,
    'baseUrl': baseUrl,
    'model': model,
    'temperature': temperature,
    'ollamaHost': ollamaHost,
    'ollamaModel': ollamaModel,
    'baiduAppid': baiduAppid,
    'baiduSecret': baiduSecret,
    'deeplKey': deeplKey,
    'deeplFree': deeplFree,
    'myMemoryEmail': myMemoryEmail,
    'timeoutSeconds': timeoutSeconds,
    'maxWorkers': maxWorkers,
    'systemPrompt': systemPrompt,
    'targetLanguage': normalizeTargetLanguage(targetLanguage),
    'requestsPerMinute': requestsPerMinute,
    'maxRetries': maxRetries,
    'useMyMemory': useMyMemory,
    'useMsEdge': useMsEdge,
    'useGoogle': useGoogle,
  };

  factory EngineConfig.fromJson(Map<String, dynamic> json) {
    final c = EngineConfig();
    c.apiKey = json['apiKey'] as String? ?? '';
    c.baseUrl = json['baseUrl'] as String? ?? 'https://api.openai.com/v1';
    c.model = json['model'] as String? ?? 'gpt-4o-mini';
    c.temperature = (json['temperature'] as num?)?.toDouble() ?? 0.3;
    c.ollamaHost = json['ollamaHost'] as String? ?? 'http://127.0.0.1:11434';
    c.ollamaModel = json['ollamaModel'] as String? ?? 'qwen2.5:7b';
    c.baiduAppid = json['baiduAppid'] as String? ?? '';
    c.baiduSecret = json['baiduSecret'] as String? ?? '';
    c.deeplKey = json['deeplKey'] as String? ?? '';
    c.deeplFree = json['deeplFree'] as bool? ?? true;
    c.myMemoryEmail = json['myMemoryEmail'] as String? ?? '';
    c.timeoutSeconds = json['timeoutSeconds'] as int? ?? 120;
    c.maxWorkers = json['maxWorkers'] as int? ?? 1;
    c.systemPrompt = json['systemPrompt'] as String? ?? defaultSystemPrompt;
    c.targetLanguage = normalizeTargetLanguage(
      json['targetLanguage'] as String? ?? kDefaultTargetLanguage,
    );
    c.requestsPerMinute = json['requestsPerMinute'] as int? ?? 0;
    c.maxRetries = json['maxRetries'] as int? ?? 2;
    c.useMyMemory = json['useMyMemory'] as bool? ?? true;
    c.useMsEdge = json['useMsEdge'] as bool? ?? false;
    c.useGoogle = json['useGoogle'] as bool? ?? false;
    return c;
  }
}

/// 默认系统提示词（MC 本地化专用）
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

/// 通用：占位符校验通过的译文才接受，否则保留原文
String _accept(String en, String zh, List<String> warns, String key) {
  final missing = checkTranslationKeepsPlaceholders(en, zh);
  if (missing.isNotEmpty) {
    warns.add('键 $key 译文缺失占位符 $missing，已保留原文');
    return en;
  }
  return zh;
}

/// ============================================================
/// Ollama 本地引擎
/// ============================================================
class OllamaEngine extends TranslateEngine {
  final EngineConfig cfg;
  OllamaEngine(this.cfg);

  @override
  TranslateEngineKind get kind => TranslateEngineKind.ollama;
  @override
  String get name => 'Ollama 本地';
  @override
  bool get isConfigured => true;
  @override
  String get configHint => '本地 Ollama（默认 http://127.0.0.1:11434）';

  Future<String> _call(List<Map<String, String>> messages) async {
    final url = '${cfg.ollamaHost.replaceAll(RegExp(r'/+$'), '')}/api/chat';
    final body = jsonEncode({
      'model': cfg.ollamaModel,
      'messages': messages,
      'stream': false,
      'format': 'json',
      'options': {'temperature': cfg.temperature},
    });
    final resp = await http
        .post(
          Uri.parse(url),
          headers: {'Content-Type': 'application/json'},
          body: body,
        )
        .timeout(Duration(seconds: cfg.timeoutSeconds));
    if (resp.statusCode != 200) {
      throw Exception('HTTP ${resp.statusCode}: ${resp.body}');
    }
    final decoded = jsonDecode(resp.body) as Map<String, dynamic>;
    final content = decoded['message']?['content'];
    if (content == null) throw Exception('响应中无 content');
    return content.toString();
  }

  @override
  Future<(Map<String, String>, List<String>)> translate(
    Map<String, String> flat, {
    ProgressCallback? progressCb,
  }) async {
    // 按估算 token 切批：长文本不再与短词条挤在同一批导致超 token。
    final batches = splitTokenBatches(flat);
    final translations = <String, String>{};
    final warnings = <String>[];

    Future<void> worker(List<String> batch) async {
      final subset = {for (final k in batch) k: flat[k]};
      final userMsg =
          '请翻译以下 Minecraft 模组词条为简体中文，返回 JSON：\n'
          '${const JsonEncoder.withIndent('  ').convert(subset)}';
      final messages = [
        {'role': 'system', 'content': cfg.systemPrompt},
        {'role': 'user', 'content': userMsg},
      ];
      Map<String, dynamic>? part;
      try {
        final content = await _call(messages);
        part = jsonDecode(content) as Map<String, dynamic>;
      } catch (e) {
        warnings.add('批次调用失败：$e');
        for (final k in batch) {
          translations[k] = flat[k] ?? '';
        }
        return;
      }
      for (final k in batch) {
        final zh = part[k];
        if (zh == null) {
          translations[k] = flat[k] ?? '';
          warnings.add('缺少键 $k 的译文，保留原文');
          continue;
        }
        translations[k] = _accept(flat[k] ?? '', zh.toString(), warnings, k);
      }
    }

    // 真 worker 消费队列：慢批次不再拖住整轮（与 Google / MyMemory 一致）。
    await runBatchWorkers(
      batches,
      cfg.maxWorkers,
      worker,
      onProgress: progressCb,
    );
    return (translations, warnings);
  }
}

/// ============================================================
/// 百度翻译引擎（需 appid + secret）
/// ============================================================
const String _baiduApi = 'https://fanyi-api.baidu.com/api/trans/vip/translate';

class BaiduEngine extends TranslateEngine {
  final EngineConfig cfg;
  BaiduEngine(this.cfg);

  @override
  TranslateEngineKind get kind => TranslateEngineKind.baidu;
  @override
  String get name => '百度翻译';
  @override
  bool get isConfigured =>
      cfg.baiduAppid.isNotEmpty && cfg.baiduSecret.isNotEmpty;
  @override
  String get configHint => '需百度翻译开放平台 appid + 密钥';

  String _sign(String q, String salt) {
    final raw = utf8.encode(cfg.baiduAppid + q + salt + cfg.baiduSecret);
    return _md5Hex(raw);
  }

  Future<String> _callOne(String q) async {
    final salt = (DateTime.now().millisecondsSinceEpoch % 10000000).toString();
    final sign = _sign(q, salt);
    final body = Uri(
      queryParameters: {
        'q': q,
        'from': 'en',
        'to': baiduTargetCode(cfg.targetLanguage),
        'appid': cfg.baiduAppid,
        'salt': salt,
        'sign': sign,
      },
    ).query;
    final resp = await http
        .post(
          Uri.parse(_baiduApi),
          headers: {'Content-Type': 'application/x-www-form-urlencoded'},
          body: body,
        )
        .timeout(Duration(seconds: cfg.timeoutSeconds));
    if (resp.statusCode != 200) {
      throw Exception('HTTP ${resp.statusCode}: ${resp.body}');
    }
    final obj = jsonDecode(resp.body) as Map<String, dynamic>;
    if (obj.containsKey('error_code')) {
      throw Exception('百度错误 ${obj['error_code']}: ${obj['error_msg']}');
    }
    final trs = obj['trans_result'] as List?;
    if (trs == null || trs.isEmpty) throw Exception('无翻译结果');
    return (trs.first as Map)['dst']?.toString() ?? '';
  }

  @override
  Future<(Map<String, String>, List<String>)> translate(
    Map<String, String> flat, {
    ProgressCallback? progressCb,
  }) async {
    final keys = flat.keys.toList();
    final total = keys.length;
    final translations = <String, String>{};
    final warnings = <String>[];
    var done = 0;
    for (final k in keys) {
      final en = flat[k] ?? '';
      try {
        final zh = await _callOne(en);
        translations[k] = _accept(en, zh, warnings, k);
      } catch (e) {
        warnings.add('条目 $k 百度失败：$e');
        translations[k] = en;
      }
      done++;
      if (done % 5 == 0 || done == total) progressCb?.call(done, total);
    }
    return (translations, warnings);
  }
}

/// ============================================================
/// DeepL 引擎（需 Auth Key，免费/付费）
/// ============================================================
const String _deeplFreeApi = 'https://api-free.deepl.com/v2/translate';
const String _deeplPaidApi = 'https://api.deepl.com/v2/translate';
const int _deeplChunk = 30;

class DeepLEngine extends TranslateEngine {
  final EngineConfig cfg;
  DeepLEngine(this.cfg);

  @override
  TranslateEngineKind get kind => TranslateEngineKind.deepl;
  @override
  String get name => 'DeepL';
  @override
  bool get isConfigured => cfg.deeplKey.isNotEmpty;
  @override
  String get configHint => '需 DeepL Auth Key（免费/付费均可）';

  Future<List<String>> _call(List<String> texts) async {
    final url = cfg.deeplFree ? _deeplFreeApi : _deeplPaidApi;
    final pairs = <String, String>{
      'target_lang': deeplTargetCode(cfg.targetLanguage),
      'source_lang': 'EN',
    };
    final body = Uri(
      queryParameters: {
        ...pairs,
        for (var i = 0; i < texts.length; i++) 'text$i': texts[i],
      },
    ).query;
    final resp = await http
        .post(
          Uri.parse(url),
          headers: {
            'Content-Type': 'application/x-www-form-urlencoded',
            'Authorization': 'DeepL-Auth-Key ${cfg.deeplKey}',
          },
          body: body,
        )
        .timeout(Duration(seconds: cfg.timeoutSeconds));
    if (resp.statusCode != 200) {
      throw Exception('HTTP ${resp.statusCode}: ${resp.body}');
    }
    final obj = jsonDecode(resp.body) as Map<String, dynamic>;
    final trs = obj['translations'] as List? ?? [];
    return trs.map((t) => (t as Map)['text']?.toString() ?? '').toList();
  }

  @override
  Future<(Map<String, String>, List<String>)> translate(
    Map<String, String> flat, {
    ProgressCallback? progressCb,
  }) async {
    final keys = flat.keys.toList();
    final chunks = <List<String>>[];
    for (var i = 0; i < keys.length; i += _deeplChunk) {
      chunks.add(
        keys.sublist(
          i,
          i + _deeplChunk > keys.length ? keys.length : i + _deeplChunk,
        ),
      );
    }
    final total = chunks.length;
    final translations = <String, String>{};
    final warnings = <String>[];
    var done = 0;
    for (final chunk in chunks) {
      final subset = [for (final k in chunk) flat[k] ?? ''];
      List<String> dsts;
      try {
        dsts = await _call(subset);
      } catch (e) {
        warnings.add('DeepL 调用失败：$e');
        for (final k in chunk) {
          translations[k] = flat[k] ?? '';
        }
        done++;
        progressCb?.call(done, total);
        continue;
      }
      for (var i = 0; i < chunk.length; i++) {
        final k = chunk[i];
        final dst = i < dsts.length ? dsts[i] : '';
        translations[k] = _accept(flat[k] ?? '', dst, warnings, k);
      }
      done++;
      progressCb?.call(done, total);
    }
    return (translations, warnings);
  }
}

/// MD5 hex（百度签名用）
String _md5Hex(List<int> bytes) => md5.convert(bytes).toString();

/// ============================================================
/// 微软 Edge / Bing 免费引擎（无需 Key，分块 POST）
/// ============================================================
const String _edgeAuthUrl = 'https://edge.microsoft.com/translate/auth';
const String _edgeTransApiBase =
    'https://api-edge.cognitive.microsofttranslator.com/translate?from=en&api-version=3.0&includeSentenceLength=true';

String _edgeTransApiFor(String target) =>
    '$_edgeTransApiBase&to=${edgeTargetCode(target)}';
const String _edgeUa =
    'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36';
const int _edgeChunk = 40;
const int _edgeMaxChars = 8000;

class MsEdgeEngine extends TranslateEngine {
  final EngineConfig cfg;
  MsEdgeEngine(this.cfg);

  String? _token;
  DateTime _tokenExp = DateTime.fromMillisecondsSinceEpoch(0);

  @override
  TranslateEngineKind get kind => TranslateEngineKind.msEdge;
  @override
  String get name => 'Edge 免费';
  @override
  bool get isConfigured => true;
  @override
  String get configHint =>
      '微软 Edge 免费通道（取票端点已停用 HTTP 404，已从免费聚合移除）';

  Future<String> _getToken({bool force = false}) async {
    if (!force && _token != null && DateTime.now().isBefore(_tokenExp)) {
      return _token!;
    }
    final resp = await http
        .get(
          Uri.parse(_edgeAuthUrl),
          headers: {'User-Agent': _edgeUa, 'Accept': '*/*'},
        )
        .timeout(Duration(seconds: _freeEngineTimeoutSeconds));
    if (resp.statusCode != 200) {
      throw Exception('Edge 鉴权失败 HTTP ${resp.statusCode}');
    }
    final jwt = resp.body.trim();
    if (jwt.isEmpty || jwt.split('.').length != 3) {
      throw Exception('Edge 鉴权返回内容异常');
    }
    _token = jwt;
    _tokenExp = DateTime.now().add(const Duration(minutes: 7));
    return jwt;
  }

  Future<List<String>> _call(List<String> texts) async {
    final jwt = await _getToken();
    final body = jsonEncode([
      for (final t in texts) {'Text': t},
    ]);
    final resp = await http
        .post(
          Uri.parse(_edgeTransApiFor(cfg.targetLanguage)),
          headers: {
            'Authorization': 'Bearer $jwt',
            'Content-Type': 'application/json',
            'User-Agent': _edgeUa,
            'Accept': 'application/json',
          },
          body: body,
        )
        .timeout(Duration(seconds: _freeEngineTimeoutSeconds));
    if (resp.statusCode == 401 || resp.statusCode == 403) {
      _token = null;
      final jwt2 = await _getToken(force: true);
      final resp2 = await http
          .post(
            Uri.parse(_edgeTransApiFor(cfg.targetLanguage)),
            headers: {
              'Authorization': 'Bearer $jwt2',
              'Content-Type': 'application/json',
              'User-Agent': _edgeUa,
              'Accept': 'application/json',
            },
            body: body,
          )
          .timeout(Duration(seconds: _freeEngineTimeoutSeconds));
      if (resp2.statusCode != 200) {
        throw Exception('Edge HTTP ${resp2.statusCode}');
      }
      return _parseEdge(resp2.body);
    }
    if (resp.statusCode != 200) {
      throw Exception('Edge HTTP ${resp.statusCode}');
    }
    return _parseEdge(resp.body);
  }

  List<String> _parseEdge(String raw) {
    final list = jsonDecode(raw) as List? ?? [];
    return [
      for (final item in list)
        () {
          final trs = (item as Map)['translations'] as List? ?? [];
          return trs.isEmpty
              ? ''
              : (trs.first as Map)['text']?.toString() ?? '';
        }(),
    ];
  }

  @override
  Future<(Map<String, String>, List<String>)> translate(
    Map<String, String> flat, {
    ProgressCallback? progressCb,
  }) async {
    final keys = flat.keys.toList();
    final translations = <String, String>{};
    final warnings = <String>[];
    final total = keys.length;
    if (total == 0) return (translations, warnings);

    // 按条数+字符数分块
    final chunks = <List<String>>[];
    var cur = <String>[];
    var curLen = 0;
    for (final k in keys) {
      final t = flat[k] ?? '';
      if (cur.isNotEmpty &&
          (cur.length >= _edgeChunk || curLen + t.length > _edgeMaxChars)) {
        chunks.add(cur);
        cur = <String>[];
        curLen = 0;
      }
      cur.add(k);
      curLen += t.length + 2;
    }
    if (cur.isNotEmpty) chunks.add(cur);

    var done = 0;
    for (final chunk in chunks) {
      final texts = [for (final k in chunk) flat[k] ?? ''];
      List<String> dsts;
      try {
        dsts = await _call(texts);
        if (dsts.length < chunk.length) {
          warnings.add('Edge 批返回条数不足（${dsts.length}/${chunk.length}），缺项保留原文');
          dsts = [...dsts, for (var i = dsts.length; i < chunk.length; i++) ''];
        }
      } catch (e) {
        warnings.add(
          'Edge 批失败：${e.toString().substring(0, e.toString().length > 120 ? 120 : e.toString().length)}',
        );
        for (final k in chunk) {
          translations[k] = flat[k] ?? '';
        }
        done += chunk.length;
        progressCb?.call(done, total);
        continue;
      }
      for (var i = 0; i < chunk.length; i++) {
        final k = chunk[i];
        final zh = (i < dsts.length ? dsts[i] : '').trim();
        if (zh.isNotEmpty &&
            checkTranslationKeepsPlaceholders(flat[k] ?? '', zh).isEmpty) {
          translations[k] = zh;
        } else {
          translations[k] = flat[k] ?? '';
        }
      }
      done += chunk.length;
      progressCb?.call(done, total);
    }
    return (translations, warnings);
  }
}

/// ============================================================
/// 两阶段占位符保护翻译（MyMemory/Google 用）
/// ============================================================
final RegExp _phRe = RegExp(
  r'(%[sdbf]|%[0-9]+\$[sdbf]|\{[0-9a-zA-Z_]+(\.[0-9a-zA-Z_]+)*\}|§[0-9a-fk-orlmn])',
);
final RegExp _edgeMarkRe = RegExp(r'ZzPh(\d+)Zz');

/// 把占位符替换成 ZzPhN 标记，返回 (保护文本, 原占位符列表)
(String, List<String>) _protect(String text) {
  final tokens = <String>[];
  final out = text.replaceAllMapped(_phRe, (m) {
    tokens.add(m.group(0)!);
    return 'ZzPh${tokens.length - 1}Zz';
  });
  return (out, tokens);
}

/// 把 ZzPhN 标记还原为原占位符
String _restore(String text, List<String> tokens) {
  if (tokens.isEmpty || text.isEmpty) return text;
  return text.replaceAllMapped(_edgeMarkRe, (m) {
    final i = int.tryParse(m.group(1) ?? '');
    if (i == null || i < 0 || i >= tokens.length) return m.group(0)!;
    return tokens[i];
  });
}

/// 还原占位符并校验，返回 (译文|空, 警告|空)
(String, String?) _finishOne(String src, String zh, List<String> toks) {
  final restored = _restore(zh, toks).trim();
  if (restored.isEmpty) return ('', null);
    if (restored.toUpperCase().contains('QUOTA')) {
      return ('', '额度提示：$quotaExceededHint');
    }
  final missing = checkTranslationKeepsPlaceholders(src, restored);
  if (missing.isNotEmpty) {
    return ('', '缺失占位符 $missing，保留原文');
  }
  return (restored, null);
}

/// 两阶段翻译：先直翻，占位符丢则保护重翻
Future<(String?, String?, String?)> _twoPhase(
  String src,
  Future<String> Function(String) callRaw,
) async {
  String? err;
  String? zh;
  try {
    final r = await callRaw(src);
    zh = r.trim().isEmpty ? null : r.trim();
  } catch (e) {
    err = e.toString();
    zh = null;
  }
  if (zh != null && zh.toUpperCase().contains('QUOTA')) {
    return (null, quotaExceededHint, err);
  }
  if (zh != null && checkTranslationKeepsPlaceholders(src, zh).isEmpty) {
    return (zh, null, err); // 直翻成功且占位符完整
  }
  // 第二轮：保护后重翻
  final (p, toks) = _protect(src);
  if (toks.isEmpty) return (null, null, err);
  String? zh2;
  try {
    final r = await callRaw(p);
    zh2 = r.trim().isEmpty ? null : r.trim();
  } catch (e) {
    return (null, null, err ?? e.toString());
  }
  if (zh2 == null) return (null, null, err);
  final (zh3, warn3) = _finishOne(src, zh2, toks);
  return (zh3, warn3, err);
}

/// ============================================================
/// Google 免费引擎（逐条 GET）
/// ============================================================
const String _googleGtxBase =
    'https://translate.googleapis.com/translate_a/single?client=gtx&sl=en&dt=t&tl=';
/// Google 并发 worker 数（豆包复测：逐条串行 8 条要 80s，改并发后约 10s）
const int _googleWorkers = 6;

class GoogleEngine extends TranslateEngine {
  final EngineConfig cfg;
  GoogleEngine(this.cfg);

  /// 连续网络类失败的次数。国内网络直连 translate.googleapis.com 必然超时，
  /// 若不加熔断，一批 163 个 mod 会每条都等满 10 秒超时，整轮跑不完。
  int _netErrors = 0;
  bool _breakerOpen = false;
  static const int _breakerThreshold = 3;

  @override
  TranslateEngineKind get kind => TranslateEngineKind.google;
  @override
  String get name => 'Google 免费';
  @override
  bool get isConfigured => true;
  @override
  String get configHint => 'Google 免费通道（无需 Key；国内网络通常不可达，需代理）';

  Future<String> _callOne(String text) async {
    if (_breakerOpen) {
      throw Exception('Google 通道已熔断（连续 $_breakerThreshold 次不可达）');
    }
    try {
      final resp = await http
          .get(
            Uri.parse(
              '$_googleGtxBase${googleTargetCode(cfg.targetLanguage)}'
              '&q=${Uri.encodeQueryComponent(text)}',
            ),
            headers: {'User-Agent': 'Mozilla/5.0'},
          )
          .timeout(Duration(seconds: _freeEngineTimeoutSeconds));
      if (resp.statusCode != 200) {
        throw Exception('Google HTTP ${resp.statusCode}');
      }
      final obj = jsonDecode(utf8.decode(resp.bodyBytes)) as List?;
      final parts = (obj != null && obj.isNotEmpty ? obj.first : null) as List?;
      if (parts == null) return '';
      final buf = StringBuffer();
      for (final p in parts) {
        if (p is List && p.isNotEmpty && p.first != null) {
          buf.write(p.first.toString());
        }
      }
      _netErrors = 0;
      return buf.toString();
    } on TimeoutException {
      _noteNetError();
      rethrow;
    } on http.ClientException {
      _noteNetError();
      rethrow;
    }
  }

  /// 只有「连不上 / 超时」才计数；HTTP 4xx/5xx 通常是限频，不该被熔断。
  void _noteNetError() {
    _netErrors++;
    if (_netErrors >= _breakerThreshold) _breakerOpen = true;
  }

  @override
  Future<(Map<String, String>, List<String>)> translate(
    Map<String, String> flat, {
    ProgressCallback? progressCb,
  }) async {
    final keys = flat.keys.toList();
    final translations = <String, String>{};
    final warnings = <String>[];
    final total = keys.length;
    if (total == 0) return (translations, warnings);

    // —— 同文案去重：相同原文只请求一次，回填到所有同文键 ——
    final textToKeys = <String, List<String>>{};
    for (final k in keys) {
      final t = (flat[k] ?? '').trim();
      if (t.isEmpty) {
        translations[k] = '';
        continue;
      }
      textToKeys.putIfAbsent(t, () => []).add(k);
    }
    final uniqueTexts = textToKeys.keys.toList();

    // —— 并发池（豆包复测 P1）：6 worker 消费唯一文本队列 ——
    // 单条 10s 超时不再逐条累加（8 条从 80s 降到约 10s）。
    final results = <String, (String?, String?)>{};
    var next = 0;
    var done = 0;
    final workers = <Future<void>>[
      for (var w = 0; w < _googleWorkers; w++)
        () async {
          while (true) {
            final i = next++;
            if (i >= uniqueTexts.length) break;
            final src = uniqueTexts[i];
            final (zh, warn, err) = await _twoPhase(src, (t) => _callOne(t));
            results[src] = (zh, warn ?? err);
            done++;
            if (done % 5 == 0 || done == uniqueTexts.length) {
              progressCb?.call(done, total);
            }
          }
        }(),
    ];
    await Future.wait(workers, eagerError: false);
    progressCb?.call(total, total);

    // —— 汇总：按原文回填所有同文键 ——
    var failCount = 0;
    textToKeys.forEach((text, ks) {
      final (zh, _) = results[text] ?? (null, '内部错误');
      if (zh != null && zh.isNotEmpty) {
        for (final k in ks) {
          translations[k] = zh;
        }
      } else {
        failCount++;
        for (final k in ks) {
          translations[k] = flat[k] ?? '';
        }
      }
    });
    if (failCount > 0) {
      // 全部唯一文本都失败，说明不是个别词条的问题，而是整条通道不可达：
      // 给出可执行的判断，而不是让用户以为软件坏了。
      if (failCount >= textToKeys.length) {
        warnings.add(
          _breakerOpen
              ? 'Google 通道不可达（连续超时已熔断），本次 $failCount 条全部保留原文。'
                  '国内网络需代理才能用 Google，建议改用 MyMemory 或大模型后端。'
              : 'Google 通道不可达，本次 $failCount 条全部保留原文。'
                  '国内网络需代理才能用 Google，建议改用 MyMemory 或大模型后端。',
        );
      } else {
        warnings.add('Google 有 $failCount 条翻译失败（不可达/超时），已保留原文');
      }
    }
    return (translations, warnings);
  }
}

/// ============================================================
/// MyMemory 免费引擎（逐条 GET，可选邮箱提升额度）
/// ============================================================
const String _myMemoryApi = 'https://api.mymemory.translated.net/get';
const int _myMemoryMaxLen = 480;
/// MyMemory 单条超时（免费通道，独立于大模型后端的 120s；豆包实测单条约 1s，
/// 卡死的通道不应拖住整轮翻译）。
const int _freeEngineTimeoutSeconds = 10;
/// MyMemory 并发 worker 数（豆包实测 8 并发 5.9x 加速、无 429，这里取 6 平衡）。
const int _myMemoryWorkers = 6;

class MyMemoryEngine extends TranslateEngine {
  final EngineConfig cfg;
  MyMemoryEngine(this.cfg);

  @override
  TranslateEngineKind get kind => TranslateEngineKind.myMemory;
  @override
  String get name => 'MyMemory';
  @override
  bool get isConfigured => true;
  @override
  String get configHint => 'MyMemory 免费（填邮箱可提升日额度到 50k 字符）';

  /// 单条请求，超时用免费引擎独立档位（不走大模型后端的 120s）。
  Future<String> _callOne(String text) async {
    final params = <String, String>{
      'q': text,
      'langpair': 'en|${myMemoryTargetCode(cfg.targetLanguage)}',
    };
    if (cfg.myMemoryEmail.isNotEmpty) params['de'] = cfg.myMemoryEmail;
    final url = Uri.parse(_myMemoryApi).replace(queryParameters: params);
    final resp = await http
        .get(url, headers: {'User-Agent': 'Mozilla/5.0'})
        .timeout(Duration(seconds: _freeEngineTimeoutSeconds));
    if (resp.statusCode != 200) {
      throw Exception('MyMemory HTTP ${resp.statusCode}');
    }
    final obj = jsonDecode(resp.body) as Map<String, dynamic>;
    if (obj['responseStatus'].toString() != '200') {
      throw Exception(
        (obj['responseDetails'] ?? obj['responseStatus']).toString(),
      );
    }
    return (obj['responseData'] as Map?)?['translatedText']?.toString() ?? '';
  }

  @override
  Future<(Map<String, String>, List<String>)> translate(
    Map<String, String> flat, {
    ProgressCallback? progressCb,
  }) async {
    final keys = flat.keys.toList();
    final total = keys.length;
    final translations = <String, String>{};
    final warnings = <String>[];
    if (total == 0) {
      progressCb?.call(0, 0);
      return (translations, warnings);
    }

    // —— 同文本去重（豆包 B5）：按原文去重，同文案只翻一次再回填 ——
    final textToKeys = <String, List<String>>{};
    for (final k in keys) {
      final t = (flat[k] ?? '').trim();
      if (t.isEmpty) {
        translations[k] = '';
        continue;
      }
      textToKeys.putIfAbsent(t, () => []).add(k);
    }
    final uniqueTexts = textToKeys.keys.toList();

    // —— 长文本分段（豆包 A5）：按句切到 ≤480，逐段翻再拼，占位符仍校验 ——
    // 返回 (整段译文, 警告)。失败返回 null。
    Future<(String?, String?)> translateOne(String src) async {
      if (src.runes.length <= _myMemoryMaxLen) {
        final (zh, warn, err) = await _twoPhase(src, (t) => _callOne(t));
        if (zh != null && zh.isNotEmpty) {
          return (zh, null);
        }
        final msg = '${err ?? ''} ${warn ?? ''}';
        if (msg.toUpperCase().contains('QUOTA') ||
            msg.toUpperCase().contains('LIMIT')) {
          return (null, '额度');
        }
        return (null, msg.trim().isEmpty ? '翻译失败' : msg);
      }
      // 分段：按句子边界（. ! ? ; ： ； 、 换行 空格）切成 ≤420 的段
      final segs = splitLongText(src, _myMemoryMaxLen - 60);
      final parts = <String>[];
      for (final seg in segs) {
        final (zh, warn, err) = await _twoPhase(seg, (t) => _callOne(t));
        if (zh != null && zh.isNotEmpty) {
          parts.add(zh);
        } else {
          final msg = '${err ?? ''} ${warn ?? ''}';
          if (msg.toUpperCase().contains('QUOTA') ||
              msg.toUpperCase().contains('LIMIT')) {
            return (null, '额度');
          }
          return (null, msg.trim().isEmpty ? '翻译失败' : msg);
        }
      }
      return (parts.join('\n'), null);
    }

    // —— 并发池：6 个 worker 消费唯一文本队列 ——
    final results = <String, (String?, String?)>{};
    var next = 0;
    var done = 0;
    final workers = <Future<void>>[
      for (var w = 0; w < _myMemoryWorkers; w++)
        () async {
          while (true) {
            final i = next++;
            if (i >= uniqueTexts.length) break;
            results[uniqueTexts[i]] = await translateOne(uniqueTexts[i]);
            done++;
            if (done % 5 == 0 || done == uniqueTexts.length) {
              progressCb?.call(done, total);
            }
          }
        }(),
    ];
    await Future.wait(workers, eagerError: false);
    progressCb?.call(total, total);

    // —— 汇总：按原文回填所有同文键 ——
    var quotaHit = false;
    var failCount = 0;
    textToKeys.forEach((text, ks) {
      final (zh, warn) = results[text] ?? (null, '内部错误');
      if (zh != null && zh.isNotEmpty) {
        for (final k in ks) {
          translations[k] = zh;
        }
      } else {
        if (warn == '额度') {
          quotaHit = true;
        } else {
          failCount++;
        }
        for (final k in ks) {
          translations[k] = flat[k] ?? '';
        }
      }
    });
    if (quotaHit) {
      warnings.add(quotaExceededHint);
    }
    if (failCount > 0) {
      warnings.add('MyMemory 有 $failCount 条翻译失败（超时/网络），已保留原文');
    }
    return (translations, warnings);
  }
}

/// 长文本按句切段：优先在句子边界（. ! ? ; : 空格 换行 中文句读）切，
/// 段长尽量贴近 [maxLen]（含保护标记余量），不超 [maxLen] + 单句超限兜底。
/// 公开为可测试函数。
List<String> splitLongText(String text, int maxLen) {
  if (text.runes.length <= maxLen) return [text];
  // 句子边界字符（在边界*之后*切，保留结尾符号）
  final runes = text.runes.toList();
  final out = <String>[];
  var i = 0;
  // 以「字符数」估算长度（中文按 1 字算；单条长度按字符数处理）
  while (i < runes.length) {
    // 找到下一个边界位置（优先让段长接近 maxLen）
    var cut = i;
    var bestCut = -1;
    var bestDist = 1 << 30;
    for (var j = i; j < runes.length && j - i <= maxLen; j++) {
      final c = runes[j];
      if (c == 0x2E || // .
          c == 0x21 || // !
          c == 0x3F || // ?
          c == 0x3B || // ;
          c == 0xFF1B || // ；
          c == 0xFF1A || // ：
          c == 0x3002 || // 。
          c == 0x0A || // \n
          c == 0x20) {
        // 空格：切成「空格后」的位置
        cut = j + 1;
        final dist = (j + 1 - i - maxLen).abs();
        if (dist < bestDist) {
          bestDist = dist;
          bestCut = cut;
        }
      }
    }
    if (bestCut > i && bestCut - i <= maxLen + 60) {
      cut = bestCut;
    } else {
      // 无边界：硬切到 maxLen（保持代理对完整）
      var hard = i + maxLen;
      if (hard >= runes.length) hard = runes.length;
      // 若切在代理对中间则回退
      if (hard < runes.length) {
        final c = runes[hard];
        if (c >= 0xD800 && c <= 0xDBFF) hard--;
      }
      cut = hard;
    }
    out.add(String.fromCharCodes(runes.sublist(i, cut)));
    i = cut;
  }
  return out;
}

/// 判断字符串是否含中文字符（CJK 统一表意文字，含扩展 A）
bool _hasCjk(String text) {
  for (final rune in text.runes) {
    if (rune >= 0x3400 && rune <= 0x9fff) return true;
  }
  return false;
}

/// ============================================================
/// OpenAI 兼容引擎（批量 + 并发 + 占位符校验）
/// ============================================================
class OpenAIEngine extends TranslateEngine {
  final EngineConfig cfg;
  OpenAIEngine(this.cfg);

  @override
  TranslateEngineKind get kind => TranslateEngineKind.openai;
  @override
  String get name => 'OpenAI 兼容';
  @override
  bool get isConfigured => cfg.apiKey.isNotEmpty;
  @override
  String get configHint => '支持 OpenAI / DeepSeek / 硅基流动 等任何兼容接口';

  /// 单次调用 /chat/completions，返回 assistant content。
  Future<String> _call(List<Map<String, String>> messages) async {
    final base = cfg.baseUrl.replaceAll(RegExp(r'/+$'), '');
    final url = '$base/chat/completions';
    final body = jsonEncode({
      'model': cfg.model,
      'messages': messages,
      'temperature': cfg.temperature,
      'response_format': {'type': 'json_object'},
    });
    final resp = await http
        .post(
          Uri.parse(url),
          headers: {
            'Content-Type': 'application/json',
            'Authorization': 'Bearer ${cfg.apiKey}',
          },
          body: body,
        )
        .timeout(Duration(seconds: cfg.timeoutSeconds));
    if (resp.statusCode != 200) {
      throw Exception('HTTP ${resp.statusCode}: ${resp.body}');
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

  /// 翻译一个批次：发 JSON 子集，校验占位符。
  Future<(Map<String, String>, List<String>)> _worker(
    List<String> batch,
    Map<String, String> flat,
  ) async {
    final localTr = <String, String>{};
    final localWarn = <String>[];
    final subset = {for (final k in batch) k: flat[k]};
    final userMsg =
        '请翻译以下词条为简体中文，返回 JSON：\n'
        '${const JsonEncoder.withIndent('  ').convert(subset)}';
    final messages = [
      {'role': 'system', 'content': cfg.systemPrompt},
      {'role': 'user', 'content': userMsg},
    ];
    Map<String, dynamic>? part;
    try {
      final content = await _call(messages);
      part = jsonDecode(content) as Map<String, dynamic>;
    } catch (e) {
      localWarn.add('批次调用失败：$e');
      for (final k in batch) {
        localTr[k] = flat[k] ?? '';
      }
      return (localTr, localWarn);
    }
    for (final k in batch) {
      final zh = part[k];
      if (zh == null) {
        localTr[k] = flat[k] ?? '';
        localWarn.add('缺少键 $k 的译文，保留原文');
        continue;
      }
      localTr[k] = _accept(flat[k] ?? '', zh.toString(), localWarn, k);
    }
    return (localTr, localWarn);
  }

  @override
  Future<(Map<String, String>, List<String>)> translate(
    Map<String, String> flat, {
    ProgressCallback? progressCb,
  }) async {
    // 按估算 token 切批：长文本不再与短词条挤在同一批导致超 token。
    final batches = splitTokenBatches(flat);
    final translations = <String, String>{};
    final warnings = <String>[];

    Future<void> run(List<String> batch) async {
      final (tr, warn) = await _worker(batch, flat);
      translations.addAll(tr);
      warnings.addAll(warn);
    }

    // 真 worker 消费队列：慢批次不再拖住整轮。
    await runBatchWorkers(
      batches,
      cfg.maxWorkers,
      run,
      onProgress: progressCb,
    );
    return (translations, warnings);
  }
}

/// ============================================================
/// 免费在线聚合引擎（MyMemory → Google 顺序 fallback）
/// ============================================================
class FreeOnlineEngine extends TranslateEngine {
  final EngineConfig cfg;

  /// 仅用于测试注入可控引擎；生产按 [_order] 现场构造。
  final List<TranslateEngine> Function()? engineFactory;

  FreeOnlineEngine(this.cfg, {this.engineFactory});

  @override
  TranslateEngineKind get kind => TranslateEngineKind.freeOnline;
  @override
  String get name => '免费聚合';
  @override
  bool get isConfigured => true;
  @override
  String get configHint => '依次尝试 MyMemory → Google，连通性预探测自动跳过不可用引擎';

  /// 按配置开关返回引擎顺序。
  /// 豆包复测：Edge 官方取票端点 edge.microsoft.com/translate/auth 已下线
  /// （HTTP 404），Bing 网页端点需反滥用 token 不稳定，故不再纳入聚合。
  /// 保留 useMsEdge 字段仅为兼容老 config.json 反序列化。
  List<TranslateEngine> _order() {
    final list = <TranslateEngine>[];
    if (cfg.useMyMemory) list.add(MyMemoryEngine(cfg));
    if (cfg.useGoogle) list.add(GoogleEngine(cfg));
    if (list.isEmpty) list.add(MyMemoryEngine(cfg)); // 全关时兜底 MyMemory
    return list;
  }

  /// 连通性预探测：连不上的引擎先剔除，避免逐批刷失败红字。
  /// 多通道**并行**探测，单条 10s 上限——与免费引擎自身单条超时一致。
  /// 此前设 3s 会在冷启动误杀可用引擎：实测 MyMemory 首次请求 7s
  /// （DNS/连接建立），后续才 1~2s，结果整条免费通道被判「全部不可用」。
  Future<List<TranslateEngine>> _probe(
    List<TranslateEngine> engines,
    List<String> warnings,
  ) async {
    final results = await Future.wait([
      for (final e in engines)
        () async {
          var ok = false;
          try {
            final (tr, _) = await e
                .translate({
                  '__t__': 'Iron Ingot',
                }, progressCb: null)
                .timeout(const Duration(seconds: 10));
            final zh = (tr['__t__'] ?? '').trim();
            ok = zh.isNotEmpty && _hasCjk(zh);
          } catch (_) {
            ok = false;
          }
          return (e, ok);
        }(),
    ]);
    final usable = <TranslateEngine>[];
    for (final (e, ok) in results) {
      if (ok) {
        usable.add(e);
      } else {
        warnings.add('[跳过] ${e.name} 当前不可用，已跳过（不影响其它引擎翻译）');
      }
    }
    return usable;
  }

  @override
  Future<(Map<String, String>, List<String>)> translate(
    Map<String, String> flat, {
    ProgressCallback? progressCb,
  }) async {
    final keys = flat.keys.toList();
    final translations = <String, String>{};
    final warnings = <String>[];
    final total = keys.length;
    if (total == 0) return (translations, warnings);

    final engines = await _probe(engineFactory?.call() ?? _order(), warnings);
    if (engines.isEmpty) {
      warnings.add('⚠ 全部免费引擎均不可用，已保留英文原文');
      for (final k in keys) {
        translations[k] = flat[k] ?? '';
      }
      progressCb?.call(total, total);
      return (translations, warnings);
    }

    var pending = keys;
    for (final engine in engines) {
      if (pending.isEmpty) break;
      final sub = {for (final k in pending) k: flat[k]!};
      var base = total - pending.length;

      (Map<String, String>, List<String>) result;
      try {
        result = await engine.translate(
          sub,
          progressCb: (done, t) {
            progressCb?.call(base + done, total);
          },
        );
      } catch (e) {
        warnings.add(
          '⚠ ${engine.name}：${e.toString().length > 120 ? e.toString().substring(0, 120) : e}',
        );
        continue;
      }
      final (tr, w) = result;
      for (final line in w) {
        warnings.add('⚠ [${engine.name}] $line');
      }
      var got = 0;
      final still = <String>[];
      for (final k in pending) {
        final zh = (tr[k] ?? '').trim();
        // 接收判据：非空、与原文不同、含中文，且不是「中文夹成句英文」的半成品。
        // 缺最后一条时，任何含单个汉字的返回都会被当成「已译出」写进语言文件
        // （例如「你已学会 the forgotten arts of the 下界」）。
        // 半成品宁可退回英文原文 + 警告，也不要污染语言文件。
        if (zh.isNotEmpty &&
            zh != (flat[k] ?? '') &&
            _hasCjk(zh) &&
            !hasResidualEnglish(flat[k], zh)) {
          translations[k] = zh;
          got++;
        } else {
          still.add(k);
        }
      }
      if (got > 0) {
        warnings.add('✅ ${engine.name} 译出 $got 条');
      }
      pending = still;
    }

    for (final k in keys) {
      translations.putIfAbsent(k, () => flat[k] ?? '');
    }
    if (pending.isNotEmpty) {
      warnings.add('⚠ ${pending.length} 条所有免费引擎均未译出，保留英文');
    }
    progressCb?.call(total, total);
    return (translations, warnings);
  }
}
