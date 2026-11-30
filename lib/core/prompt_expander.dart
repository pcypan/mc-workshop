/// 角色描述扩写：把「孙悟空」这类短输入/中文角色名，交给文本大模型扩写成
/// 完整的英文 Minecraft 皮肤角色外观描述，再送入图像 API 出图。
///
/// 复用皮肤生成器里已填的图像 API Key（同一家服务商通常也提供 chat 接口），
/// 不要求用户额外再配一份文本 Key。失败时抛 [PromptExpandException]，
/// 由调用方降级用原始输入，不阻断生成。
library;

import 'dart:convert';

import 'package:http/http.dart' as http;

import 'http_client.dart' show newHttpClient;
import 'image_api.dart' show ImageApiConfig;

/// 扩写用的文本模型（按图像服务商映射，优先免费/便宜款）。
const Map<String, String> kExpandModels = {
  'siliconflow': 'Qwen/Qwen2.5-7B-Instruct',
  'zhipu': 'glm-4-flash',
  'dashscope': 'qwen-turbo',
  'openai': 'gpt-4o-mini',
};

/// 自定义接口的兜底文本模型。
const String kExpandModelFallback = 'gpt-4o-mini';

/// 扩写系统提示词：明确只要英文外观描述，禁止展开图/UV 等术语。
const String kPromptExpandSystem =
    'You are a Minecraft skin design assistant. Expand the user\'s short '
    'character name or rough description into a detailed ENGLISH visual '
    'description for an in-game Minecraft player skin.\n'
    'Rules:\n'
    '- Output ONLY the expanded English description, 60 to 120 words. '
    'No quotes, no JSON, no explanation, no preamble.\n'
    '- Describe in order: hair and visible face, top clothing with main '
    'colors, trousers, shoes, ONE distinctive accent, and how the BACK of '
    'the outfit looks. Keep the face visible.\n'
    '- Use simple concrete words and bold color names.\n'
    '- Describe only how the character LOOKS. NEVER mention texture atlas, '
    'UV layout, unwrapped sheet, image generation, canvas, prompt, or 3D '
    'rendering.\n'
    '- If the user gives a Chinese character name (e.g. 孙悟空/哪吒), identify '
    'the character and describe its iconic original appearance in English.\n'
    '- Respect the requested body type if stated.';

/// 扩写运行时配置。
class PromptExpandConfig {
  final String apiKey;
  final String baseUrl;
  final String model;

  const PromptExpandConfig({
    required this.apiKey,
    required this.baseUrl,
    required this.model,
  });

  /// 从图像 API 配置推导：Key 沿用，端点/模型按服务商切换。
  factory PromptExpandConfig.fromImageApi(
    ImageApiConfig cfg, {
    String? modelOverride,
  }) {
    final base0 = cfg.baseUrl.trim().replaceFirst(RegExp(r'/+$'), '');
    String base = base0;
    // 通义万相图像端点是 /api/v1，chat 兼容端点在 /compatible-mode/v1。
    if (base.contains('dashscope.aliyuncs.com')) {
      base = 'https://dashscope.aliyuncs.com/compatible-mode/v1';
    }
    final model = (modelOverride != null && modelOverride.trim().isNotEmpty)
        ? modelOverride.trim()
        : (kExpandModels[cfg.provider] ?? kExpandModelFallback);
    return PromptExpandConfig(
      apiKey: cfg.apiKey.trim(),
      baseUrl: base,
      model: model,
    );
  }

  bool get configured => apiKey.isNotEmpty && baseUrl.isNotEmpty;
}

/// 扩写失败的可读异常。
class PromptExpandException implements Exception {
  final String message;
  const PromptExpandException(this.message);

  @override
  String toString() => message;
}

/// 判断输入是否需要扩写：含中日韩字符，或英文过短（< 12 字符）。
bool shouldExpandPrompt(String input) {
  final t = input.trim();
  if (t.isEmpty) return false;
  if (RegExp(r'[\u3400-\u9fff\u3040-\u30ff\uac00-\ud7af]').hasMatch(t)) {
    return true;
  }
  return t.length < 12;
}

/// 文本模型客户端：走 OpenAI 兼容的 /chat/completions。
class PromptExpander {
  PromptExpander({
    http.Client? client,
    this.timeout = const Duration(seconds: 60),
  }) : _client = client ?? newHttpClient();

  final http.Client _client;
  final Duration timeout;

  /// 把短输入扩写成英文外观描述，返回可直接送入 buildSkinPrompt 的文本。
  Future<String> expand(
    PromptExpandConfig cfg,
    String input, {
    bool slim = false,
    String? systemPrompt,
  }) async {
    if (!cfg.configured) {
      throw const PromptExpandException(
        '扩写服务未配置：请先在皮肤生成器里填写图像 API Key。',
      );
    }
    final t = input.trim();
    if (t.isEmpty) {
      throw const PromptExpandException('扩写内容为空。');
    }
    final body = jsonEncode({
      'model': cfg.model,
      'messages': [
        {'role': 'system', 'content': systemPrompt ?? kPromptExpandSystem},
        {
          'role': 'user',
          'content': 'Character: $t'
              '${slim ? '\nBody type: female, slim (Alex) model.' : '\nBody type: male, classic (Steve) model.'}',
        },
      ],
      'temperature': 0.7,
      'max_tokens': 400,
    });
    final resp = await _client
        .post(
          Uri.parse('${cfg.baseUrl}/chat/completions'),
          headers: {
            'Content-Type': 'application/json',
            'Authorization': 'Bearer ${cfg.apiKey}',
          },
          body: body,
        )
        .timeout(timeout);
    if (resp.statusCode < 200 || resp.statusCode >= 300) {
      String detail = resp.body;
      try {
        final m = jsonDecode(resp.body);
        if (m is Map && m['error'] is Map && m['error']['message'] is String) {
          detail = m['error']['message'] as String;
        }
      } catch (_) {}
      throw PromptExpandException(
        '扩写接口失败（${resp.statusCode}）：${detail.length > 160 ? detail.substring(0, 160) : detail}',
      );
    }
    Map<String, dynamic> map;
    try {
      final decoded = jsonDecode(resp.body);
      if (decoded is! Map<String, dynamic>) {
        throw const PromptExpandException('扩写接口响应不是 JSON 对象。');
      }
      map = decoded;
    } on FormatException {
      throw const PromptExpandException('扩写接口响应不是合法 JSON。');
    }
    final choices = map['choices'];
    if (choices is! List || choices.isEmpty) {
      throw const PromptExpandException('扩写接口未返回内容。');
    }
    final first = choices.first;
    final msg = first is Map ? first['message'] : null;
    final content = msg is Map ? msg['content'] : null;
    if (content is! String || content.trim().isEmpty) {
      throw const PromptExpandException('扩写接口返回内容为空。');
    }
    var text = content.trim();
    // 去掉模型偶尔套的引号/代码块围栏。
    if (text.startsWith('```') && text.endsWith('```')) {
      text = text.substring(3, text.length - 3).trim();
    }
    if (text.length >= 2 &&
        ((text.startsWith('"') && text.endsWith('"')) ||
            (text.startsWith("'") && text.endsWith("'")))) {
      text = text.substring(1, text.length - 1).trim();
    }
    if (text.length > 800) text = text.substring(0, 800).trimRight();
    return text;
  }
}
