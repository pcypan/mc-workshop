/// 视觉理解通道：把一张图片 + 一段指令发进多模态 chat，取回文字。
///
/// 为什么单独一层而不是复用 `openai_translate.dart`：
///
/// 1. 多模态请求的 `content` 是**数组**（`[{type:image_url}, {type:text}]`），
///    翻译那边一律是字符串，混在一起会让两边的错误处理互相污染；
/// 2. 视觉接口对思考参数、`max_tokens`、超时的容忍度都不同（实测同一张图
///    12–24s，文本模型 4s），需要独立的超时与预算；
/// 3. 关键兼容点：不少网关把响应的 `content` 返回成
///    `[{"type":"text","text":"..."}]`，而 `parseChatChoice` 只认 String，
///    会解析成空串，进而被上层误判成「空内容 → 重试 → 降级」。所以这里
///    统一用 [contentToText] 归一化。
///
/// 本层**只负责发请求与解析文字**，不做任何业务判断；调用方（如
/// `skin_reference.dart`）自己决定失败时怎么退。
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import 'chat_completion.dart';
import 'http_client.dart';

/// 视觉接口配置。baseUrl / apiKey 直接复用翻译引擎那一套，只单独挑模型。
class VisionChatConfig {
  const VisionChatConfig({
    required this.baseUrl,
    required this.apiKey,
    required this.model,
  });

  final String baseUrl;
  final String apiKey;
  final String model;

  bool get configured =>
      baseUrl.trim().isNotEmpty &&
      apiKey.trim().isNotEmpty &&
      model.trim().isNotEmpty;
}

/// 视觉调用失败。[message] 已经是可直接展示给用户的中文说明。
class VisionChatException implements Exception {
  const VisionChatException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// 把 `choices[0].message.content` 归一化成纯文本（实现见 chat_completion）。
///
/// 单独导出一次是为了让调用方不必同时 import 两个文件。
String visionContentToText(Object? content) => contentToText(content);

/// 发一次「图片 + 文字」的多模态请求，返回模型输出的正文。
///
/// 抛 [VisionChatException]：未配置、HTTP 非 2xx、响应不是 JSON、正文为空。
/// 网络层异常（超时、连接失败）原样向上抛，由调用方决定是否降级。
Future<String> chatWithImage(
  VisionChatConfig cfg, {
  required Uint8List imageBytes,
  String mimeType = 'image/png',
  required String systemPrompt,
  required String userText,
  double temperature = 0.2,
  int maxTokens = 1400,
  Duration timeout = const Duration(seconds: 120),
  http.Client? client,
}) async {
  if (!cfg.configured) {
    throw const VisionChatException(
      '视觉接口未配置：请在「设置 → 皮肤生成」选择多模态模型。',
    );
  }
  if (imageBytes.isEmpty) {
    throw const VisionChatException('参考图是空的，请重新选择图片。');
  }

  final dataUrl = 'data:$mimeType;base64,${base64Encode(imageBytes)}';
  final payload = <String, dynamic>{
    'model': cfg.model.trim(),
    'temperature': temperature,
    'max_tokens': maxTokens,
    'messages': <Map<String, dynamic>>[
      {'role': 'system', 'content': systemPrompt},
      {
        'role': 'user',
        'content': <Map<String, dynamic>>[
          {
            'type': 'image_url',
            'image_url': {'url': dataUrl},
          },
          {'type': 'text', 'text': userText},
        ],
      },
    ],
  };

  final ownsClient = client == null;
  final effective = client ?? newHttpClient();
  late http.Response resp;
  try {
    resp = await postChatCompletionWithThinking(
      baseUrl: cfg.baseUrl,
      apiKey: cfg.apiKey,
      payload: payload,
      // 视觉模型多为非推理型；传错由 postChatCompletionWithThinking 自动去掉重发。
      thinkingParams: thinkingParamsFor(cfg.baseUrl, model: cfg.model),
      timeout: timeout,
      client: effective,
    );
  } finally {
    if (ownsClient) effective.close();
  }

  if (resp.statusCode < 200 || resp.statusCode >= 300) {
    throw VisionChatException(
      '视觉接口返回 HTTP ${resp.statusCode}：'
      '${chatCompletionError(resp)}',
    );
  }

  final Map<String, dynamic> json;
  try {
    final decoded = jsonDecode(utf8.decode(resp.bodyBytes));
    if (decoded is! Map<String, dynamic>) {
      throw const VisionChatException('视觉接口返回的不是 JSON 对象。');
    }
    json = decoded;
  } on VisionChatException {
    rethrow;
  } catch (_) {
    throw const VisionChatException('视觉接口返回的内容无法解析为 JSON。');
  }

  final choices = json['choices'];
  if (choices is! List || choices.isEmpty) {
    throw VisionChatException(
      '视觉接口没有返回 choices：${chatCompletionError(resp)}',
    );
  }
  final first = choices.first;
  final message = first is Map ? first['message'] : null;
  final text = contentToText(message is Map ? message['content'] : null).trim();
  if (text.isEmpty) {
    final finish = first is Map ? ('${first['finish_reason'] ?? ''}') : '';
    throw VisionChatException(
      '视觉接口返回了空内容${finish.isEmpty ? '' : '（finish_reason=$finish）'}；'
      '可尝试调大 max_tokens 或换一个多模态模型。',
    );
  }
  return text;
}

/// 从一段可能带 ```json 围栏的文本里抠出第一个 JSON 对象。
///
/// 视觉模型经常把 JSON 包在 markdown 代码块里，或者前后带一句解释。
/// 找不到成对的大括号就返回 null，由调用方决定报错文案。
Map<String, dynamic>? extractJsonObject(String text) {
  final trimmed = text.trim();
  if (trimmed.isEmpty) return null;
  final direct = _tryParse(trimmed);
  if (direct != null) return direct;
  // 去掉 ```json ... ``` 围栏后再试一次。
  final fence = RegExp(r'```(?:json)?\s*([\s\S]*?)```').firstMatch(trimmed);
  if (fence != null) {
    final inner = _tryParse(fence.group(1) ?? '');
    if (inner != null) return inner;
  }
  // 最后退化成「第一个 { 到最后一个 }」的切片。
  final start = trimmed.indexOf('{');
  final end = trimmed.lastIndexOf('}');
  if (start >= 0 && end > start) {
    return _tryParse(trimmed.substring(start, end + 1));
  }
  return null;
}

Map<String, dynamic>? _tryParse(String raw) {
  final t = raw.trim();
  if (t.isEmpty) return null;
  try {
    final decoded = jsonDecode(t);
    return decoded is Map<String, dynamic> ? decoded : null;
  } catch (_) {
    return null;
  }
}