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

/// 智谱（BigModel / z.ai）系的思考相关请求字段。
///
/// 只有智谱认这些字段；别家可能把未知字段当错误拒掉，所以按 baseUrl 的
/// host 判断，识别不到就返回空 Map（调用处用 `...?` 直接展开）。
///
/// - 普通模型（如 glm-4.7-flash / glm-4-flash）：发 `thinking.type=disabled`
///   关闭思维链，省掉思考 token 与延迟。
/// - GLM-5.3 / 5.4 等「始终思考」模型：不支持 disabled（传了会 HTTP 400 /
///   code 1210「该模型始终思考，不支持关闭思考」），改发 `reasoning_effort:
///   low` 把思考压到最低档；默认 max 档会把 max_tokens 整个吃光导致 content
///   为空（实测 2048 token 全是 reasoning）。
Map<String, dynamic> thinkingParamsFor(String baseUrl, {String model = ''}) {
  final b = baseUrl.toLowerCase();
  if (!(b.contains('bigmodel.cn') || b.contains('z.ai'))) return const {};
  final m = model.trim().toLowerCase();
  if (RegExp(r'^glm-(?:5\.[3-9]|[6-9](?:\.|$))').hasMatch(m)) {
    return const {'reasoning_effort': 'low'};
  }
  return const {
    'thinking': {'type': 'disabled'},
  };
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
    content: content is String ? content : '',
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
    if (m is Map && m['error'] is Map && m['error']['message'] is String) {
      detail = m['error']['message'] as String;
    }
  } catch (_) {
    // 不是 JSON（网关 HTML 错误页等）就原样返回。
  }
  return detail.length > maxLen ? detail.substring(0, maxLen) : detail;
}
