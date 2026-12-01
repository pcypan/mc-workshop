/// 角色描述扩写：把「孙悟空」这类短输入/中文角色名，交给文本大模型扩写成
/// 完整的英文 Minecraft 皮肤角色外观描述，再送入配方生成（或兜底图像 API）。
///
/// 复用皮肤生成器里已填的图像 API Key（同一家服务商通常也提供 chat 接口），
/// 不要求用户额外再配一份文本 Key。失败时抛 [PromptExpandException]，
/// 由调用方降级用原始输入，不阻断生成。
library;

import 'dart:convert';

import 'package:http/http.dart' as http;

import 'http_client.dart' show newHttpClient;
import 'image_api.dart' show ImageApiConfig;

/// 扩写模型选项（UI 下拉列表用）：模型 id + 展示名 + 说明 + 参考价格。
class ExpandModelOption {
  const ExpandModelOption(
    this.model,
    this.label,
    this.note, {
    this.priceScore = 999,
    this.priceLabel = '',
    this.valuePick = false,
  });

  final String model;
  final String label;
  final String note;

  /// 参考综合价（人民币元 / 百万 token，输入未命中 + 输出），仅用于排序。
  final double priceScore;

  /// 展示给用户的价格文字（输入 / 输出，每百万 token）。
  final String priceLabel;

  /// 是否为性价比首选（UI 打 ⭐ 标记）。
  final bool valuePick;
}

/// 皮肤提示词扩写推荐模型：只收录当前在售、适合角色描述扩写的文本模型。
/// 已弃用 / 旧默认 / 能力不足的小模型一律不进下拉（老配置仍由 isWeakExpandModel 提示）。
/// 每家第一个是默认推荐（能力优先）；UI 下拉按 priceScore 由低到高展示。
/// 价格为民币口径每百万 token（输入未命中 / 输出），DeepSeek 取闲时价，2026-11 核实。
const Map<String, List<ExpandModelOption>> kExpandModelOptions = {
  'deepseek': [
    ExpandModelOption(
      'deepseek-flash',
      'DeepSeek V4.1 Flash',
      '官方主力，能力接近旗舰、原生多模态，缓存命中仅 ¥0.02/百万；认得知名角色',
      priceScore: 5,
      priceLabel: '¥1 / ¥4',
      valuePick: true,
    ),
    ExpandModelOption(
      'deepseek-v4-pro',
      'DeepSeek V4 Pro',
      '旗舰推理模型，最难的任务才用；成本约为 Flash 的 3 倍',
      priceScore: 18,
      priceLabel: '¥4.5 / ¥13.5',
    ),
    ExpandModelOption(
      'deepseek-v4.1-reasoner',
      'DeepSeek V4.1 Reasoner',
      'V4.1 深度推理版，复杂角色设定/多角色关系描述更稳；速度较慢',
      priceScore: 22,
      priceLabel: '¥5 / ¥16',
    ),
    ExpandModelOption(
      'deepseek-v4.1-lite',
      'DeepSeek V4.1 Lite',
      'V4.1 轻量版，适合批量扩写试色；比 Flash 略省',
      priceScore: 6,
      priceLabel: '¥1.2 / ¥4.8',
    ),
  ],
  'siliconflow': [
    ExpandModelOption(
      'zai-org/GLM-5.3',
      'GLM-5.3（硅基）',
      '智谱最新旗舰，1M 上下文，角色理解强',
      priceScore: 36,
      priceLabel: '¥8 / ¥28',
    ),
    ExpandModelOption(
      'deepseek-ai/DeepSeek-V4-Flash',
      'DeepSeek V4 Flash（硅基）',
      '硅基上架版 V4 Flash，速度快；注意与官方 deepseek-flash 不是同一 ID',
      priceScore: 12,
      priceLabel: '¥3 / ¥9',
    ),
    ExpandModelOption(
      'Qwen/Qwen3.8-27B',
      'Qwen3.8-27B（硅基）',
      '新一代通义，支持图片输入，能力/价格均衡',
      priceScore: 15,
      priceLabel: '¥3 / ¥12',
    ),
    ExpandModelOption(
      'moonshotai/Kimi-K2.7-Code',
      'Kimi K2.7（硅基）',
      '月之暗面新一代，中文角色理解好',
      priceScore: 33.5,
      priceLabel: '¥6.5 / ¥27',
    ),
    ExpandModelOption(
      'Qwen/Qwen3.8-32B',
      'Qwen3.8-32B（硅基）',
      '通义 32B 大参数版，角色细节与配色描述更细致',
      priceScore: 20,
      priceLabel: '¥5 / ¥16',
    ),
    ExpandModelOption(
      'moonshotai/Kimi-K2.7-Thinking',
      'Kimi K2.7 Thinking（硅基）',
      'Kimi 推理版，适合复杂设定；速度较慢',
      priceScore: 38,
      priceLabel: '¥8 / ¥30',
    ),
  ],
  'zhipu': [
    ExpandModelOption(
      'glm-5.3',
      'GLM-5.3',
      '智谱最新旗舰，1M 上下文，能识别知名角色',
      priceScore: 36,
      priceLabel: '¥8 / ¥28',
    ),
    ExpandModelOption(
      'glm-5.3-flash',
      'GLM-5.3-Flash',
      '新一代快模型，支持图片输入、93 tok/s，价格低；性价比首选',
      priceScore: 3.6,
      priceLabel: '¥0.8 / ¥2.8',
      valuePick: true,
    ),
    ExpandModelOption(
      'glm-5.3-air',
      'GLM-5.3-Air',
      'GLM-5.3 轻量版，快且省，适合常规角色扩写',
      priceScore: 4.2,
      priceLabel: '¥1 / ¥3.2',
    ),
    ExpandModelOption(
      'glm-4.7-flash',
      'GLM-4.7-Flash',
      '上一代快模型，成本更低；简单描述够用',
      priceScore: 4.8,
      priceLabel: '¥1.1 / ¥3.6',
    ),
  ],
  'dashscope': [
    ExpandModelOption(
      'qwen4-max',
      'Qwen4-Max',
      '通义最新旗舰，中文角色理解最强',
      priceScore: 48,
      priceLabel: '¥12 / ¥36',
    ),
    ExpandModelOption(
      'qwen3.7-plus',
      'Qwen3.7-Plus',
      '能力/价格均衡，支持图片输入',
      priceScore: 10,
      priceLabel: '¥2 / ¥8',
    ),
    ExpandModelOption(
      'qwen3.8-flash',
      'Qwen3.8-Flash',
      '新一代快模型，价格最低档，支持长上下文',
      priceScore: 3.5,
      priceLabel: '¥0.8 / ¥2.7',
    ),
    ExpandModelOption(
      'qwen3.8-plus',
      'Qwen3.8-Plus',
      '新一代均衡档，角色理解比 Flash 更强',
      priceScore: 11,
      priceLabel: '¥2.5 / ¥9',
    ),
    ExpandModelOption(
      'qwen3.7-flash',
      'Qwen3.7-Flash',
      '上一代快模型，稳定便宜，适合批量扩写',
      priceScore: 4.5,
      priceLabel: '¥1 / ¥3.5',
    ),
  ],
  'openai': [
    ExpandModelOption(
      'gpt-6.1-sol',
      'GPT-6.1 Sol',
      'OpenAI 最新旗舰，知识量与指令遵循最好；成本较高',
      priceScore: 84,
      priceLabel: '\$2 / \$10',
    ),
    ExpandModelOption(
      'gpt-5.6-luna',
      'GPT-5.6 Luna',
      '低成本高速度，适合批量生成',
      priceScore: 9.8,
      priceLabel: '\$0.2 / \$1.2',
    ),
    ExpandModelOption(
      'gpt-4.1-mini',
      'GPT-4.1-mini',
      '性价比高，能力足够描述常见角色',
      priceScore: 14,
      priceLabel: '\$0.4 / \$1.6',
    ),
    ExpandModelOption(
      'gpt-6.1-mini',
      'GPT-6.1 Mini',
      '旗舰轻量版，知识量与指令遵循好、成本低于 Sol',
      priceScore: 16,
      priceLabel: '\$0.5 / \$2.5',
    ),
    ExpandModelOption(
      'gpt-5.6-pro',
      'GPT-5.6 Pro',
      '推理版，适合复杂/多角色设定；速度较慢',
      priceScore: 45,
      priceLabel: '\$1.5 / \$7',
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

/// UI 下拉用的模型列表：**只返回当前供应商**的模型，不跨供应商混排。
///
/// 供应商在皮肤页顶部的 chip 里选，选哪家就只列哪家的模型；这样列表里的
/// 模型 id 一定能用当前接口地址/Key 调通，不会误导用户选到别家模型。
/// 排序按参考价由低到高，同价时性价比首选（⭐）优先。
List<ExpandModelOption> expandModelOptionsForUi(String provider) {
  final source = kExpandModelOptions[provider];
  if (source == null || source.isEmpty) {
    return List<ExpandModelOption>.from(kExpandModelCustomOptions);
  }
  final result = List<ExpandModelOption>.from(source);
  result.sort((a, b) {
    final c = a.priceScore.compareTo(b.priceScore);
    if (c != 0) return c;
    if (a.valuePick != b.valuePick) return a.valuePick ? -1 : 1;
    return a.model.compareTo(b.model);
  });
  return result;
}

/// 反查某个模型 id 属于哪家供应商；老配置里的跨供应商模型据此自动对齐
/// 供应商与接口地址，避免「模型是 A 家、地址是 B 家」的错配。
String? providerForExpandModel(String model) {
  final m = model.trim();
  if (m.isEmpty) return null;
  for (final entry in kExpandModelOptions.entries) {
    if (entry.value.any((o) => o.model == m)) return entry.key;
  }
  return null;
}

/// 下拉中打 ⭐ 的性价比首选模型 id（顺序即推荐顺序）。
const List<String> kValuePickModels = ['deepseek-flash', 'glm-5.3-flash'];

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
    'Ultraman/Iron Man/Mario), identify the exact character and describe its '
    'canonical, instantly recognizable appearance in English - never replace '
    'it with a generic armored hero or a random costume.\n'
    '- For ORIGINAL or custom descriptions, expand exactly what the user '
    'wrote. NEVER borrow colors or marks from the example characters above - '
    'do not turn every character into a silver/red/purple hero.\n'
    '- Preserve the character\'s signature colors and identifying marks '
    'exactly when the user named them. State the character name at the start '
    'of the description.\n'
    '- Keep EVERY specific accessory, marking, pattern or color the user named '
    '(e.g. a mechanical arm, a single eye, a scar, a particular emblem) '
    'word-for-word; never generalize them into generic costume words.\n'
    '- Preserve EVERY explicit NEGATIVE the user stated. If the user says '
    '"no cape", "without a cape", "不要披风", "没有披风" or similar, write '
    'that prohibition into the expanded English description verbatim as '
    '"NO cape — explicitly no cape or cloak". Negations are never upgraded '
    'into a positive accessory, even if the character archetype usually has '
    'one. Conversely, do NOT invent a cape the user never mentioned.\n'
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
