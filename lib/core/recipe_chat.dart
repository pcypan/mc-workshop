part of 'recipe_generator.dart';

/// 从图像 API 配置构造 chat 配置（复用扩写器推导逻辑）。
PromptExpandConfig recipeChatConfig(ImageApiConfig cfg, String model) =>
    PromptExpandConfig.fromImageApi(cfg, modelOverride: model);

/// 从**翻译引擎配置**构造 chat 配置。
///
/// 这是皮肤生成的主路：和汉化共用同一套 baseUrl / apiKey / model，
/// 用户只需在设置页配一次，不用再为皮肤生成单独维护一份 Key。
/// 这样也彻底避开「皮肤 Key 是 A 家的、地址是 B 家的」这类归属错配。
///
/// [modelOverride] 为空时用翻译自己的模型。配方对模型的要求是「能稳定
/// 输出 JSON」，翻译模型通常都满足。
/// 皮肤生成实际使用的文本模型。
///
/// 优先用独立的「皮肤生成模型」（强模型，锁配色/认 IP），老配置没填过
/// 才回退到汉化模型——这样升级前后行为都成立，不会突然要求用户重配。
String skinDesignModel(EngineConfig engine, String expandModel) {
  final e = expandModel.trim();
  return e.isNotEmpty ? e : engine.model.trim();
}

PromptExpandConfig recipeChatConfigFromEngine(
  EngineConfig engine, {
  String modelOverride = '',
}) {
  final m = modelOverride.trim().isNotEmpty
      ? modelOverride.trim()
      : engine.model.trim();
  return PromptExpandConfig(
    baseUrl: engine.baseUrl.trim(),
    apiKey: engine.apiKey.trim(),
    model: m,
  );
}

/// 用文本模型给角色名生成 JSON 皮肤配方。
Future<SkinRecipe> generateRecipe(
  ImageApiConfig cfg,
  String character, {
  required String model,
  bool slim = false,
  http.Client? client,
  Duration timeout = const Duration(seconds: 90),
  RawRecipeObserver? onRawRecipe,
  /// 采样温度。生产链路不要传，保持 0.3（见 [generateRecipeFromEngine] 同名参数）。
  double temperature = 0.3,
}) {
  final chatCfg = recipeChatConfig(cfg, model);
  if (!chatCfg.configured) {
    throw const RecipeGenException('配写服务未配置：请先填写图像 API Key。');
  }
  return _generateRecipeWithChat(
    chatCfg,
    character,
    slim: slim,
    client: client,
    timeout: timeout,
    onRawRecipe: onRawRecipe,
    temperature: temperature,
  );
}

/// 用**翻译引擎配置**生成配方 —— 皮肤生成的主路。
///
/// 与 [generateRecipe] 的唯一区别是连接配置的来源：这条路直接吃
/// 汉化那套（`cfg.engine`），不再需要皮肤自己的 Key / 地址 / 模型。
/// 之所以单独开一个入口而不是复用 [generateRecipe]，是因为后者签名
/// 要的是 `ImageApiConfig`，硬塞 engine 得先造一个假的 presets，
/// 反而更容易出错。
Future<SkinRecipe> generateRecipeFromEngine(
  EngineConfig engine,
  String character, {
  String modelOverride = '',
  bool slim = false,
  http.Client? client,
  Duration timeout = const Duration(seconds: 90),
  RawRecipeObserver? onRawRecipe,
  /// 采样温度。生产链路不要传，保持 0.3。
  ///
  /// 做成参数是为了 A/B 实测时能固定输出（见 `expand()` 同名参数注释）：
  /// 写死 0.3 时同一份样本两次生成会有 7–8 个字段同时不同，改动无法归因。
  double temperature = 0.3,

  /// 是否允许命中本地 canonical 预设。
  ///
  /// 带参考图时必须为 false：图是事实，canonical 是「我们认为这个角色长
  /// 什么样」。两者同时存在时如果仍走 canonical，用户会看到一张与参考图
  /// 无关的皮肤，而且没有任何报错 —— 静默走错路最难排查。
  bool allowPreset = true,

  /// 定向回炉的整改清单（见 `skin_review.dart` 的 `toRepairPrompt`）。
  ///
  /// 只在「上一轮审查没过」时传：拼在用户消息末尾，点名要修哪几项，其余
  /// 字段保持模型自己的设计。传了它就必须跳过 canonical —— 预设是固定写法，
  /// 改不了接缝和明度，走预设等于把整改请求丢掉。
  String repairHints = '',
}) {
  final chatCfg =
      recipeChatConfigFromEngine(engine, modelOverride: modelOverride);
  if (!chatCfg.configured) {
    throw const RecipeGenException(
      '未配置翻译接口：请先到「设置 → 翻译服务」填好 API 地址与 Key。',
    );
  }
  return _generateRecipeWithChat(
    chatCfg,
    character,
    slim: slim,
    allowPreset: allowPreset && repairHints.trim().isEmpty,
    repairHints: repairHints,
    client: client,
    timeout: timeout,
    onRawRecipe: onRawRecipe,
    temperature: temperature,
  );
}

/// 两个公开入口共用的实现：只管「拿 chat 配置去要 JSON 配方」。
Future<SkinRecipe> _generateRecipeWithChat(
  PromptExpandConfig chatCfg,
  String character, {
  required bool slim,
  bool allowPreset = true,
  String repairHints = '',
  http.Client? client,
  Duration timeout = const Duration(seconds: 90),
  RawRecipeObserver? onRawRecipe,
  double temperature = 0.3,
}) async {
  final t = character.trim();
  if (t.isEmpty) throw const RecipeGenException('角色描述为空。');

  // canonical 角色先用本地标准配方，避免模型把披风主色扩散成全身纯色。
  // 带参考图时（allowPreset=false）必须跳过：否则用户传的图会被静默忽略。
  if (allowPreset) {
    final preset = canonicalRecipeFor(t);
    if (preset != null) return ensureCapeFromDescription(preset, t);
  }

  // 弱模型走精简提示词：长指令对小模型反而是干扰，容易输出非法 JSON。
  final systemPrompt = isWeakExpandModel(chatCfg.model)
      ? kRecipeGenSystemLite
      : kRecipeGenSystem;
  // 2400：实测普通配方已用约 819 token，旧值 1200 余量仅约 380，字段更细
  // 或模型啰嗦时 JSON 会被截断，parseRecipeResponse 只会报“不是合法 JSON”。
  // 智谱默认带思维链，必须显式关闭，否则额度会被 reasoning 吃光导致 content
  // 为空；若仍被 max_tokens 截断（finish_reason=length）自动翻倍预算重试一次。
  const baseMaxTokens = 2400;
  var maxTokens = baseMaxTokens;
  final thinkingParams = thinkingParamsFor(chatCfg.baseUrl, model: chatCfg.model);
  final messages = <Map<String, dynamic>>[
    {'role': 'system', 'content': systemPrompt},
    {
      'role': 'user',
      'content': 'Character to design as a Minecraft pixel skin: $t'
          '${slim ? '\nBody type: female, slim (Alex) model.' : '\nBody type: male, classic (Steve) model.'}'
          // 回炉清单放在最后：模型对消息末尾的指令服从度最高，而这里
          // 恰恰是需要它「只改这几项、别动其它」的地方。
          '${repairHints.trim().isEmpty ? '' : '\n\n${repairHints.trim()}'}',
    },
  ];
  final ownsClient = client == null;
  final effectiveClient = client ?? newHttpClient();
  late ChatChoiceView view;
  try {
    for (var attempt = 0; ; attempt++) {
      http.Response resp;
      try {
        resp = await postChatCompletionWithThinking(
          baseUrl: chatCfg.baseUrl,
          apiKey: chatCfg.apiKey,
          payload: {
            'model': chatCfg.model,
            'messages': messages,
            // 低温度让配色/结构稳定，避免旗舰模型自由发挥破坏 JSON。
            'temperature': temperature,
            'max_tokens': maxTokens,
          },
          thinkingParams: thinkingParams,
          timeout: timeout,
          client: effectiveClient,
        );
      } on http.ClientException catch (e) {
        throw RecipeGenException('配方接口网络错误：$e');
      }
      if (resp.statusCode < 200 || resp.statusCode >= 300) {
        throw RecipeGenException(
          '配方接口失败（${resp.statusCode}）：${chatCompletionError(resp)}',
        );
      }
      // 按 UTF-8 解码字节（不依赖响应头的 charset），避免中文角色名乱码。
      final bodyText = decodeChatBody(resp);
      Map<String, dynamic> map;
      try {
        final decoded = jsonDecode(bodyText);
        if (decoded is! Map<String, dynamic>) {
          throw const RecipeGenException('配方接口响应不是 JSON 对象。');
        }
        map = decoded;
      } on FormatException {
        throw const RecipeGenException('配方接口响应不是合法 JSON。');
      }
      final choices = map['choices'];
      if (choices is! List || choices.isEmpty) {
        throw const RecipeGenException('配方接口未返回内容。');
      }
      view = parseChatChoice(map);
      final needRetry = view.truncated ||
          (view.content.trim().isEmpty && view.hasReasoning);
      if (!needRetry) break;
      if (attempt >= 1) {
        throw RecipeGenException(
          view.truncated
              ? '配方接口输出被截断（max_tokens=$maxTokens 用尽，finish_reason=length）。'
              : '配方接口返回内容为空（模型思考耗尽了 max_tokens=$maxTokens）。',
        );
      }
      maxTokens = maxTokens * 2 > 8192 ? 8192 : maxTokens * 2;
    }
  } finally {
    // 原先自己 new 出来的 client 从不关闭，长会话里会攒下一堆连接。
    if (ownsClient) effectiveClient.close();
  }
  final content = view.content;
  if (content.trim().isEmpty) {
    throw const RecipeGenException('配方接口返回内容为空。');
  }
  try {
    // 顺序很重要：先把非法枚举值归一化，再做描述兜底。
    // 否则 "detailed|none" 这类值会绕过后面的判定。
    final recipe = normalizeEnumFields(ensureInnerDetail(parseRecipeResponse(content)));
    // 埋点钩子在补全之前触发：此刻的配方还保留着模型「没给值」的原貌。
    // 回调内部若抛异常不能影响主流程——埋点是旁路，不是必经之路。
    if (onRawRecipe != null) {
      try {
        onRawRecipe(recipe);
      } catch (_) {}
    }
    // 确定性兜底：披风按描述双向判定，纹样未点名则清空（防模型脑补格纹）。
    // 最后注入「已移出提示词」的恒定字段并挑花纹色 —— 必须排在清空之后，
    // 否则会给已被清掉的部位选色。
    return ensureCapeFromDescription(
      normalizeRenderFields(ensurePatternFromDescription(recipe, t)),
      t,
    );
  } on FormatException catch (e) {
    throw RecipeGenException('模型返回的配方不是合法 JSON：$e');
  }
}

/// 内置标准配方里各部位的实际颜色，作为「参考图上没看到的部位」的先验。
///
/// 为什么不写一张 zone → hex 的固定表：配方里的颜色是按 key 引用的（`base` /
/// `accent` / `glow`…），同一个 key 在不同角色身上是完全不同的色。只有走
/// `SkinRecipe.color()` 解析出来的，才是这个角色真正的颜色；写死表必然过期。
///
/// 返回 `null` 表示这个输入没有内置配方（不是"有配方但没颜色"）。
Map<String, String>? presetZoneColors(String input) {
  final r = canonicalRecipeFor(input);
  if (r == null) return null;
  String? hex(Color? c) {
    if (c == null) return null;
    return '#${(c.toARGB32() & 0xFFFFFF).toRadixString(16).padLeft(6, '0').toUpperCase()}';
  }

  final out = <String, String>{};
  void put(String zone, Color? c) {
    final h = hex(c);
    if (h != null) out[zone] = h;
  }

  put('inner_garment', r.color(r.body.base));
  put('outer_garment', r.color(r.outer.jacket));
  put('trim', r.color('trim') ?? r.color(r.outer.hatTrim));
  put('boots', r.color(r.legs.boot));
  put('belt', r.color(r.legs.belt));
  put('hair', r.color('hair') ?? r.color(r.outer.hat));
  put('skin', r.color(r.head.base));
  put('emblem', r.color(r.body.emblem));
  return out.isEmpty ? null : out;
}
