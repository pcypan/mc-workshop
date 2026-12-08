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
