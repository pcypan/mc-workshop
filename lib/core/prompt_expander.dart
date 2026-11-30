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

/// 扩写模型选项（UI 下拉列表用）：模型 id + 展示名 + 说明。
class ExpandModelOption {
  const ExpandModelOption(this.model, this.label, this.note);

  final String model;
  final String label;
  final String note;
}

/// 按服务商列出的扩写模型，第一个是默认推荐（知识量大、认得知名角色）。
///
/// 关键：扩写「迪迦奥特曼」这类中文 IP 名时，小模型（7B/flash/turbo）
/// 不认识角色，会泛化成通用蓝色机甲；旗舰模型知识量大，能还原标志性配色。
const Map<String, List<ExpandModelOption>> kExpandModelOptions = {
  /// DeepSeek 官方 API：旧名 deepseek-chat / deepseek-reasoner 已于 2026-07 停用，
  /// 现役只有 deepseek-flash（V4.1 Flash）与 deepseek-v4-pro。
  'deepseek': [
    ExpandModelOption(
      'deepseek-flash',
      'DeepSeek V4.1 Flash（推荐）',
      '现役主力，552B MoE、原生视觉理解，便宜且认得知名角色；闲时半价',
    ),
    ExpandModelOption(
      'deepseek-v4-pro',
      'DeepSeek V4 Pro',
      '旗舰推理模型，知识量大；成本高于 Flash',
    ),
  ],
  'siliconflow': [
    ExpandModelOption(
      'Qwen/Qwen2.5-72B-Instruct',
      'Qwen2.5-72B（推荐）',
      '知识量大，认得迪迦奥特曼等知名角色，能保住银红紫配色；按量计费',
    ),
    ExpandModelOption(
      'deepseek-ai/DeepSeek-V4-Flash',
      'DeepSeek V4 Flash（硅基）',
      '硅基流动上架版 V4 Flash，速度快；注意与官方 deepseek-flash 不是同一 ID',
    ),
    ExpandModelOption(
      'zai-org/GLM-5.3',
      'GLM-5.3（硅基）',
      '智谱最新旗舰，1M 上下文，角色理解强',
    ),
    ExpandModelOption(
      'Qwen/Qwen3.8-27B',
      'Qwen3.8-27B（硅基）',
      '新一代通义，支持图片输入，性价比较好',
    ),
    ExpandModelOption(
      'moonshotai/Kimi-K2.7-Code',
      'Kimi K2.7（硅基）',
      '月之暗面新一代，中文角色理解好',
    ),
    ExpandModelOption(
      'deepseek-ai/DeepSeek-V3',
      'DeepSeek-V3',
      '中文理解强、价格低，知名角色识别较好',
    ),
    ExpandModelOption(
      'Qwen/Qwen2.5-32B-Instruct',
      'Qwen2.5-32B',
      '知识/价格均衡',
    ),
    ExpandModelOption(
      'Qwen/Qwen2.5-7B-Instruct',
      'Qwen2.5-7B（旧默认）',
      '快、便宜，但不认识冷门/中文角色名，容易泛化',
    ),
  ],
  'zhipu': [
    ExpandModelOption(
      'glm-5.3',
      'GLM-5.3（推荐）',
      '智谱最新旗舰，1M 上下文，能识别知名角色；按量计费',
    ),
    ExpandModelOption(
      'glm-5.3-flash',
      'GLM-5.3-Flash',
      '新版快模型，支持图片输入，价格低、速度较快',
    ),
    ExpandModelOption('glm-5.2', 'GLM-5.2', '上一代旗舰，能力/价格均衡'),
    ExpandModelOption('glm-4.7', 'GLM-4.7', '上一代模型，知识量足够'),
    ExpandModelOption(
      'glm-4.7-flash',
      'GLM-4.7-Flash',
      '免费快速，可作为低成本备选',
    ),
    ExpandModelOption('glm-4-plus', 'GLM-4-Plus（旧）', '旧旗舰，可用但已过时'),
    ExpandModelOption(
      'glm-4-flash',
      'GLM-4-Flash（旧默认）',
      '免费快速，但不认识冷门/中文角色名',
    ),
  ],
  'dashscope': [
    ExpandModelOption(
      'qwen4-max',
      'Qwen4-Max（推荐）',
      '通义最新旗舰，中文角色理解最强；按量计费',
    ),
    ExpandModelOption('qwen3.8-max', 'Qwen3.8-Max', '新一代旗舰，支持图片输入'),
    ExpandModelOption('qwen3.7-plus', 'Qwen3.7-Plus', '能力/价格均衡'),
    ExpandModelOption('qwen3.8-flash', 'Qwen3.8-Flash', '新一代快模型，价格低'),
    ExpandModelOption(
      'qwen-max',
      'Qwen-Max（旧）',
      '旧旗舰，中文角色理解强但已过时',
    ),
    ExpandModelOption('qwen-plus', 'Qwen-Plus', '能力/价格均衡'),
    ExpandModelOption(
      'qwen-turbo',
      'Qwen-Turbo（旧默认）',
      '快速便宜，但不认识冷门/中文角色名',
    ),
  ],
  'openai': [
    ExpandModelOption(
      'gpt-6.1-sol',
      'GPT-6.1 Sol（推荐）',
      'OpenAI 最新旗舰，知识量与指令遵循最好；成本较高',
    ),
    ExpandModelOption('gpt-5.6-luna', 'GPT-5.6 Luna', '低成本高速度，适合批量生成'),
    ExpandModelOption('gpt-5.6-sol', 'GPT-5.6 Sol', '上一代旗舰，能力均衡'),
    ExpandModelOption('gpt-4.1-mini', 'GPT-4.1-mini', '性价比高'),
    ExpandModelOption(
      'gpt-4o',
      'GPT-4o（旧默认，已弃用）',
      '官方已列入弃用，建议换用新模型',
    ),
    ExpandModelOption(
      'gpt-4o-mini',
      'GPT-4o-mini（旧）',
      '快、便宜，但知名角色容易认错',
    ),
  ],
};

/// 供应商展示名：用于跨供应商下拉里给模型标来源。
const Map<String, String> kExpandProviderLabels = {
  'deepseek': 'DeepSeek',
  'siliconflow': '硅基流动',
  'zhipu': '智谱 GLM',
  'dashscope': '通义千问',
  'openai': 'OpenAI',
  'glm': '智谱 GLM',
  'qwen': '通义千问',
  'kimi': 'Kimi',
  'custom': '自定义',
};

/// UI 下拉用的完整模型列表：当前供应商推荐项排前面，其余服务商的主流模型
/// 也一并列出（模型名带来源前缀），最后去重。
///
/// 皮肤页的供应商 chip 来自「图像」预设（不含 DeepSeek），但皮肤主流程是
/// chat 文本模型，且 Key/地址可继承翻译配置，所以必须允许跨供应商选模型。
List<ExpandModelOption> expandModelOptionsForUi(String provider) {
  final preferred = kExpandModelOptions[provider] ?? const <ExpandModelOption>[];
  final result = <ExpandModelOption>[...preferred];
  final seen = <String>{for (final o in preferred) o.model};
  for (final entry in kExpandModelOptions.entries) {
    if (entry.key == provider) continue;
    final label = kExpandProviderLabels[entry.key] ?? entry.key;
    for (final o in entry.value) {
      if (seen.add(o.model)) {
        result.add(ExpandModelOption(
          o.model,
          '$label · ${o.label}',
          '${o.note}（需把接口地址/Key 换成对应服务商）',
        ));
      }
    }
  }
  if (result.isEmpty) result.addAll(kExpandModelCustomOptions);
  return result;
}

/// 自定义接口的兜底选项。
const List<ExpandModelOption> kExpandModelCustomOptions = [
  ExpandModelOption(
    'gpt-4o-mini',
    '自定义（按下面填的模型名）',
    '自定义服务商请直接填兼容 chat 接口的模型名',
  ),
];

/// 某服务商的默认扩写模型（推荐项第一个）。
String defaultExpandModelFor(String provider) {
  final opts = kExpandModelOptions[provider];
  if (opts != null && opts.isNotEmpty) return opts.first.model;
  return kExpandModelCustomOptions.first.model;
}

/// 该模型是否为旧默认的小模型（界面上给「容易认错角色」提示）。
bool isWeakExpandModel(String model) => const {
      'Qwen/Qwen2.5-7B-Instruct',
      'glm-4-flash',
      'glm-4-plus',
      'qwen-turbo',
      'qwen-max',
      'gpt-4o-mini',
      'gpt-4o',
      // 已停用的 DeepSeek 旧名，选了必然请求失败。
      'deepseek-chat',
      'deepseek-reasoner',
    }.contains(model.trim());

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
    '- If the user gives a famous character name (e.g. 孙悟空/哪吒/迪迦奥特曼/'
    'Ultraman/Iron Man/Mario), you MUST first identify the exact character and '
    'describe its canonical, instantly recognizable appearance in English - '
    'never replace it with a generic armored hero or a random costume.\n'
    '- Preserve the character\'s signature colors and identifying marks '
    'exactly (e.g. Ultraman Tiga is silver, crimson red and royal purple with '
    'a glowing blue chest color timer and yellow eyes). State the canonical '
    'English character name at the start of the description.\n'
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
        : defaultExpandModelFor(cfg.provider);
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
