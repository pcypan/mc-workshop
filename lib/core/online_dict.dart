/// 在线标准译文查询：模组翻译参考词典（dict.vmct.top）。
///
/// 数据说明（务必阅读）：
/// - 数据源：VM汉化组 i18n-Dict-Extender 的增强版词典（CC BY-NC-SA 4.0），
///   数据源自 CFPA 团队及模组官方直译。
/// - 本项目为免费非商业工具，在线查询仅取词条译文，不做二次分发。
///
/// 设计目标：汉化流程中，对「本地内置词库未命中」的英文原文先查在线词典，
/// 命中则用社区标准译文直接预填（省 LLM token、译文更规范），未命中才走 LLM。
///
/// 实现要点：
/// - 查询按短语精确匹配（加引号），取 frequency 最高（出现频次最高）的译文。
/// - 进程级内存缓存：同一任务内重复查询不重复发请求。
/// - 网络失败 / 超时 / 无结果一律返回 null，静默降级到 LLM，绝不影响主流程。
/// - 使用 [setHttpClientFactoryForTesting] 注入的 client，可单测。
library;

import 'dart:async';
import 'dart:convert';

import 'http_client.dart';

/// 词典 API 基础地址（生产域名）。测试可通过 [setDictApiBaseForTesting] 覆盖。
String kDictApiBase = 'https://dict.vmct.top/api/dict';

/// 单次查询超时：词典查询必须在 LLM 启动前快速完成，超时就放弃。
const Duration _kQueryTimeout = Duration(seconds: 6);

/// 进程级查询缓存：{原文: 译文}。同一批量任务内重复词条（如多个 jar 都有
/// 同一物品名）只查一次。缓存无上限（词条量小，且原文即 key，天然去重）。
final Map<String, String> _cache = {};

/// 并发去重：同一原文并发查询时只发一次请求，其余等待同一 Future。
final Map<String, Future<String?>> _inflight = {};

/// 仅供测试：覆盖 API 基础地址。
void setDictApiBaseForTesting(String base) => kDictApiBase = base;

/// 仅供测试：清空查询缓存与 in-flight 表。
void resetDictCacheForTesting() {
  _cache.clear();
  _inflight.clear();
}

/// 查询单个原文的标准译文。
///
/// 返回 `null` 表示：未命中 / 网络失败 / 超时 / 服务不可用 —— 调用方应
/// 静默降级到 LLM。绝不抛出异常（除 HTTP 客户端自身抛出的非网络类异常，
/// 也一律捕获）。
Future<String?> queryStandardTranslation(String origin) async {
  final key = origin.trim();
  if (key.isEmpty) return null;
  final cached = _cache[key];
  if (cached != null) return cached;
  final inFlight = _inflight[key];
  if (inFlight != null) return inFlight;

  final fut = _queryRemote(key);
  _inflight[key] = fut;
  try {
    final result = await fut;
    if (result != null) _cache[key] = result;
    return result;
  } finally {
    _inflight.remove(key);
  }
}

/// 批量查询：输入 {待翻键: 原文}，返回 {待翻键: 标准译文}（仅命中项）。
/// 逐条查在线词典较慢（每条一次 HTTP），批量只用于明确开关开启时。
Future<Map<String, String>> queryStandardTranslations(
  Map<String, String> remaining,
) async {
  final out = <String, String>{};
  if (remaining.isEmpty) return out;
  // 并发有限：一次最多 8 个并行请求，避免打爆免费 API。
  final entries = remaining.entries.toList();
  const batch = 8;
  for (var i = 0; i < entries.length; i += batch) {
    final chunk = entries.sublist(
      i,
      i + batch > entries.length ? entries.length : i + batch,
    );
    final results = await Future.wait(
      chunk.map((e) async {
        final zh = await queryStandardTranslation(e.value);
        return (e.key, zh);
      }),
    );
    for (final (k, zh) in results) {
      if (zh != null && zh.isNotEmpty) out[k] = zh;
    }
  }
  return out;
}

Future<String?> _queryRemote(String origin) async {
  final client = newHttpClient();
  try {
    // 短语加引号做精确匹配（API 高级语法），避免 "Iron Ingot" 被拆词。
    final q = Uri.encodeQueryComponent('"$origin"');
    final uri = Uri.parse('$kDictApiBase/search?q=$q&mode=en2zh&page=1');
    final resp = await client.get(uri).timeout(_kQueryTimeout);
    if (resp.statusCode != 200) return null;
    // bodyBytes 用 utf8 解码：http.Response.body 默认按 latin-1 解码，
    // 中文译文会抛 "Contains invalid characters"。
    final body = jsonDecode(utf8.decode(resp.bodyBytes)) as Map<String, dynamic>;
    final results = body['results'] as List<dynamic>?;
    if (results == null || results.isEmpty) return null;
    // 取 frequency 最高（出现频次最高）的译文作为标准译文。
    String? best;
    var bestFreq = -1;
    for (final r in results) {
      if (r is! Map<String, dynamic>) continue;
      final zh = r['trans_name'] as String?;
      final freq = (r['frequency'] as num?)?.toInt() ?? 0;
      if (zh == null || zh.trim().isEmpty) continue;
      if (freq > bestFreq) {
        best = zh;
        bestFreq = freq;
      }
    }
    if (best == null || !best.trim().contains(RegExp(r'[\u4e00-\u9fff]'))) {
      return null; // 无中文译名，不是可用译文
    }
    return best.trim();
  } catch (_) {
    return null; // 网络/解析失败一律降级
  } finally {
    client.close();
  }
}
