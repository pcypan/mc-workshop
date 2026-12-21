/// OpenAI 兼容 `/chat/completions` 的最小公共发送层。
///
/// 1.7.39 之前有四处各自拼 URL、写鉴权头、设置超时：
/// `engines.dart`（翻译引擎）、`openai_translate.dart`（带重试的翻译链路）、
/// `prompt_expander.dart`（皮肤 prompt 扩写）、`recipe_generator.dart`（配方生成）。
/// 它们的 body 参数、重试策略、限流、异常类型各不相同，强行合并反而会
/// 互相绑死；这里只统一「URL 归一 + 鉴权头 + POST + 超时」这一层。
library;

import 'dart:convert';

import 'package:http/http.dart' as http;

/// 发一次 chat/completions 请求，返回原始响应（状态码与 body 由调用方处理）。
///
/// [body] 为已 `jsonEncode` 的字符串：重试链路可以复用同一份编码结果，
/// 不必每轮重新序列化。[client] 由调用方提供时不负责关闭（可能是长生命周期
/// 的共享 client 或测试注入的 mock）；未提供时内部新建并及时关闭。
Future<http.Response> postChatCompletion({
  required String baseUrl,
  required String apiKey,
  required String body,
  required Duration timeout,
  http.Client? client,
}) async {
  final base = baseUrl.trim().replaceAll(RegExp(r'/+$'), '');
  final ownsClient = client == null;
  final effective = client ?? http.Client();
  try {
    return await effective
        .post(
          Uri.parse('$base/chat/completions'),
          headers: {
            'Content-Type': 'application/json',
            'Authorization': 'Bearer $apiKey',
          },
          body: body,
        )
        .timeout(timeout);
  } finally {
    if (ownsClient) effective.close();
  }
}

/// 统一按 UTF-8 解码响应体（不依赖响应头的 charset），避免中文或非 ASCII 乱码。
String decodeChatBody(http.Response resp) =>
    utf8.decode(resp.bodyBytes, allowMalformed: true);

/// 各供应商/模型的思考相关请求字段（尽量关闭或压到最低档）。
///
/// 思考模型默认开启思维链，会把 max_tokens 耗在 reasoning 上（智谱实测会
/// 直接返回空 content）并成倍增加延迟与花费。这里按供应商与模型家族给出
/// 对应的关闭写法：
/// - 智谱 BigModel / z.ai：普通模型发 `thinking.type=disabled`；GLM-5.3+ 属
///   「始终思考」模型，传 disabled 会 HTTP 400 / code 1210，改发
///   `reasoning_effort: low`（默认 max 档会把 2048 token 全吃光）。
/// - DeepSeek 官方：默认开启思考，`thinking.type=disabled` 关闭。
/// - 硅基流动：实测全清单模型都接受 `thinking.type=disabled`（支持关闭的
///   生效，强制思考的忽略，不会 400）。
/// - Kimi / Moonshot：K3 系列始终思考且传 disabled 会被 400，改发
///   `reasoning_effort: low`；K2.6 用 `thinking.type=disabled`；K2.7-Code
///   始终思考且不支持 reasoning_effort，moonshot-v1 非思考，二者不传。
/// - 通义千问（百炼 DashScope）：`enable_thinking: false`。
/// - 魔搭 ModelScope：Qwen 系 `enable_thinking: false`；Kimi K3 / GLM-5.3+
///   用 `reasoning_effort: low`；其余尝试 `thinking.type=disabled`。
/// - OpenAI：GPT-5/6 与 o 系列推理模型用 `reasoning_effort: low`；GPT-4 等
///   非推理型号不传（传了会 400）。
/// - 其它自定义接口：统一尝试 `thinking.type=disabled`；若服务端拒绝，由
///   [postChatCompletionWithThinking] 自动去掉参数重发并缓存结果。
Map<String, dynamic> thinkingParamsFor(String baseUrl, {String model = ''}) {
  final b = baseUrl.toLowerCase();
  final m = model.trim().toLowerCase();
  // 去掉 `zai-org/`、`Qwen/` 之类的提供方前缀，按裸模型名判断。
  final slash = m.lastIndexOf('/');
  final bare = slash >= 0 ? m.substring(slash + 1) : m;
  const disabled = {
    'thinking': {'type': 'disabled'},
  };
  const lowEffort = {'reasoning_effort': 'low'};
  final alwaysThinkingGlm = RegExp(r'^glm-(?:5\.[3-9]|[6-9](?:\.|$))');
  final alwaysThinkingKimi = RegExp(r'^kimi-k(?:3|[4-9])');

  // 智谱 BigModel / z.ai
  if (b.contains('bigmodel.cn') || b.contains('z.ai')) {
    return alwaysThinkingGlm.hasMatch(bare) ? lowEffort : disabled;
  }
  // DeepSeek 官方
  if (b.contains('deepseek.com')) return disabled;
  // 硅基流动
  if (b.contains('siliconflow.cn')) return disabled;
  // Kimi / Moonshot
  if (b.contains('moonshot.cn') ||
      b.contains('moonshot.ai') ||
      b.contains('kimi.com') ||
      bare.startsWith('kimi-')) {
    if (alwaysThinkingKimi.hasMatch(bare)) return lowEffort;
    if (RegExp(r'^kimi-k2\.6').hasMatch(bare)) return disabled;
    return const {};
  }
  // 通义千问（百炼）
  if (b.contains('dashscope')) {
    return bare.startsWith('qwen') ? const {'enable_thinking': false} : const {};
  }
  // 魔搭 ModelScope
  if (b.contains('modelscope')) {
    if (bare.startsWith('qwen')) return const {'enable_thinking': false};
    if (alwaysThinkingKimi.hasMatch(bare)) return lowEffort;
    if (alwaysThinkingGlm.hasMatch(bare)) return lowEffort;
    return disabled;
  }
  // OpenAI：仅推理型号可调 reasoning_effort
  if (b.contains('openai.com')) {
    if (RegExp(r'^(?:gpt-[5-9]|o[1-9])').hasMatch(bare)) return lowEffort;
    return const {};
  }
  // 自定义 / 未知网关：先尝试关闭思考，被拒绝时自动降级
  return disabled;
}

/// 记录已被服务端拒绝思考参数的 `host|model`，后续请求直接不带，避免反复 400。
final Set<String> _thinkingParamRejected = <String>{};

/// 测试用：清空思考参数拒绝缓存，避免用例之间相互影响。
void resetThinkingParamRejectionCache() => _thinkingParamRejected.clear();

/// 发一次 chat/completions 请求，自动带上思考参数；若接口或模型不接受这些
/// 字段（HTTP 400/422 且错误文本提到 thinking / reasoning_effort），自动去掉
/// 参数重发一次，并缓存该 `host|model`，之后的请求不再重复试探。
Future<http.Response> postChatCompletionWithThinking({
  required String baseUrl,
  required String apiKey,
  required Map<String, dynamic> payload,
  required Map<String, dynamic> thinkingParams,
  required Duration timeout,
  http.Client? client,
}) async {
  final model = payload['model'] is String ? payload['model'] as String : '';
  final cacheKey = _thinkingCacheKey(baseUrl, model);
  final params = _thinkingParamRejected.contains(cacheKey)
      ? const <String, dynamic>{}
      : thinkingParams;
  var resp = await postChatCompletion(
    baseUrl: baseUrl,
    apiKey: apiKey,
    body: jsonEncode({...payload, ...params}),
    timeout: timeout,
    client: client,
  );
  if (params.isNotEmpty &&
      (resp.statusCode < 200 || resp.statusCode >= 300) &&
      _isThinkingParamRejected(resp)) {
    _thinkingParamRejected.add(cacheKey);
    resp = await postChatCompletion(
      baseUrl: baseUrl,
      apiKey: apiKey,
      body: jsonEncode(payload),
      timeout: timeout,
      client: client,
    );
  }
  return resp;
}

String _thinkingCacheKey(String baseUrl, String model) {
  final uri = Uri.tryParse(baseUrl.trim());
  final host = (uri != null && uri.host.isNotEmpty)
      ? uri.host.toLowerCase()
      : baseUrl.trim().toLowerCase();
  return '$host|${model.trim().toLowerCase()}';
}

bool _isThinkingParamRejected(http.Response resp) {
  if (resp.statusCode != 400 && resp.statusCode != 422) return false;
  final detail = decodeChatBody(resp).toLowerCase();
  return detail.contains('thinking') || detail.contains('reasoning_effort');
}

/// 从 `/chat/completions` 响应里抽取 `choices[0]` 的关键字段。
///
/// [truncated] 依据 `finish_reason == 'length'`；[hasReasoning] 表示模型
/// 返回了思考内容（reasoning_content），这类模型在 max_tokens 不足时会把
/// 额度全部耗在思考上，导致 `content` 为空。
class ChatChoiceView {
  const ChatChoiceView({
    required this.content,
    required this.finishReason,
    required this.reasoningChars,
  });

  final String content;
  final String finishReason;
  final int reasoningChars;

  bool get truncated => finishReason == 'length';
  bool get hasReasoning => reasoningChars > 0;
}

/// 把 `choices[0].message.content` 归一化成纯文本。
///
/// 三种形态都要认，少一种就会静默变成「空内容」：
/// - `"..."`                         —— 标准 OpenAI 文本模型；
/// - `[{"type":"text","text":"…"}]`  —— 多模态输出 / 部分网关的数组形态；
/// - `{"text":"…"}`                  —— 少数实现的单对象形态。
///
/// 空内容会被上层当成「模型没答」，进而触发重试与降级，所以这里必须宽容：
/// 只要里面有一处文字就拼出来，实在没有才返回空串。
String contentToText(Object? content) {
  if (content is String) return content;
  if (content is List) {
    final buf = StringBuffer();
    for (final part in content) {
      if (part is String) {
        buf.write(part);
        continue;
      }
      if (part is! Map) continue;
      final text = part['text'];
      if (text is String) {
        buf.write(text);
        continue;
      }
      final inner = part['content'];
      if (inner is String) buf.write(inner);
    }
    return buf.toString();
  }
  if (content is Map) {
    final text = content['text'];
    if (text is String) return text;
  }
  return '';
}

ChatChoiceView parseChatChoice(Map<String, dynamic> map) {
  final choices = map['choices'];
  if (choices is! List || choices.isEmpty) {
    return const ChatChoiceView(
      content: '',
      finishReason: '',
      reasoningChars: 0,
    );
  }
  final first = choices.first;
  final msg = first is Map ? first['message'] : null;
  final content = msg is Map ? msg['content'] : null;
  final reasoning = msg is Map ? msg['reasoning_content'] : null;
  final finish = first is Map ? first['finish_reason'] : null;
  return ChatChoiceView(
    // 多模态网关会把 content 返成数组，只认 String 会解析成空串，
    // 上层随即误判「空内容 → 重试 → 降级」。统一走 contentToText。
    content: contentToText(content),
    finishReason: finish is String ? finish : '',
    reasoningChars: reasoning is String ? reasoning.length : 0,
  );
}

/// 从失败响应里取一段可读的错误说明。
///
/// 优先取 OpenAI 风格的 `error.message`，否则退回响应体；用 `bodyBytes` +
/// `allowMalformed` 解码，避免非 UTF-8 响应直接抛 FormatException 把真正的
/// HTTP 错误盖掉。统一截断，防止把整页 HTML 塞进 UI 提示里。
String chatCompletionError(http.Response resp, {int maxLen = 160}) {
  String detail;
  try {
    detail = utf8.decode(resp.bodyBytes, allowMalformed: true);
  } catch (_) {
    detail = resp.body;
  }
  try {
    final m = jsonDecode(detail);
    if (m is Map) {
      final err = m['error'];
      if (err is Map && err['message'] is String) {
        detail = err['message'] as String;
      } else if (err is String && err.isNotEmpty) {
        detail = err;
      } else if (m['message'] is String && (m['message'] as String).isNotEmpty) {
        // 硅基流动等网关用 {code, message}，不是 OpenAI 的 {error:{message}}。
        // 不认这个形状，界面上就只剩一句"接口失败（400）："，看不到原因。
        final code = m['code'];
        final msg = m['message'] as String;
        detail = code == null ? msg : '$msg（$code）';
      }
    }
  } catch (_) {
    // 不是 JSON（网关 HTML 错误页等）就原样返回。
  }
  return detail.length > maxLen ? detail.substring(0, maxLen) : detail;
}
