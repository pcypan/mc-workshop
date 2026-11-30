/// 皮肤配方生成器：让文本大模型输出结构化 JSON 皮肤配方，本地按 UV 精确绘制。
///
/// 这是复刻豆包 make_tiga_skin.py 流程的关键一环：豆包让模型写 PIL 脚本按 UV
/// 填色块；这里让模型输出更安全的 JSON（不执行模型生成的代码），由本地
/// pixel_skin_painter 按同样的 UV 坐标逐像素绘制。
///
/// 复用皮肤生成器里已填的图像 API Key / chat 兼容端点，不额外要 Key。
/// 失败抛 [RecipeGenException]，由调用方降级到原来的文生图流程。
library;

import 'dart:convert';

import 'package:http/http.dart' as http;

import 'http_client.dart' show newHttpClient;
import 'image_api.dart' show ImageApiConfig;
import 'prompt_expander.dart' show PromptExpandConfig;
import 'skin_recipe.dart';

/// 配方系统提示词：把 UV 零件规则讲清楚，要求输出严格 JSON。
///
/// 关键：强制模型认真实角色（迪迦）的标准配色，禁止泛化；每个部位只给色名
/// 引用 palette，避免同一个颜色被写成多个近似 hex 导致配色不统一。
const String kRecipeGenSystem =
    'You are a Minecraft pixel skin designer. Output ONLY ONE JSON object '
    '(no markdown fence, no explanation) describing a 64x64 Steve skin '
    'using a flat-color palette and simple geometric parts.\n'
    'Schema (all color fields are palette key names or "#RRGGBB" or "none"):\n'
    '{\n'
    '  "name": "character name",\n'
    '  "palette": {"base":"#RRGGBB","dark":"#RRGGBB","light":"#RRGGBB",'
    '"accent":"#RRGGBB","accent2":"#RRGGBB","eye":"#RRGGBB",'
    '"glow":"#RRGGBB","trim":"#RRGGBB"},\n'
    '  "head": {"base":"base","crest":"accent|none",'
    '"crestStyle":"center|horns|stripe|none","foreheadGem":"glow|none",'
    '"eyeStyle":"oval|narrow|visor|none","eye":"eye","jaw":"dark"},\n'
    '  "body": {"base":"base","chest":"accent|none","side":"accent2",'
    '"inner":"accent|none","emblem":"glow|none","lower":"dark"},\n'
    '  "arms": {"base":"base","shoulder":"accent|none","side":"accent2|none",'
    '"wrist":"accent|none","lower":"dark"},\n'
    '  "legs": {"base":"base","center":"accent|none","side":"accent2|none",'
    '"boot":"dark"},\n'
    '  "outer": {"hat":"base|accent|dark|none",'
    '"hatStyle":"helmet|hair|cap","hatTrim":"accent|none",'
    '"jacket":"base|accent|none","sleeves":"base|accent|none",'
    '"pants":"base|accent|none","glasses":"trim|none",'
    '"glassesStyle":"round|square|visor","cuffs":"accent|none"},\n'
    '  "cape": {"enabled":true|false,"base":"accent|none",'
    '"trim":"trim|none","emblem":"glow|none","style":"plain|border|emblem"}\n'
    '}\n'
    'Rules:\n'
    '- Base/dark/light are the main suit color and its shading; '
    'accent is the main trim color; accent2 is the secondary side color.\n'
    '- Keep it FLAT and BLOCKY: few bold colors, no gradients, no textures. '
    'Think 16-bit pixel art, not realistic.\n'
    '- Famous character names MUST use canonical colors and marks. '
    'Ultraman Tiga Multi Type = silver base (#C8CCD4), dark silver (#969CA6), '
    'crimson red accent (#C4182C), royal purple accent2 (#6A3D9A), '
    'yellow eyes (#F5D547), blue chest color timer (#3EC6FF), '
    'red head crest, small blue forehead crystal.\n'
    '- Use "none" to omit a part (e.g. a character with no chest emblem).\n'
    '- IMPORTANT: ANALYZE THE CHARACTER and add the accessories they actually '
    'wear. Do not blindly leave everything "none". Famous examples:\n'
    '  * Superman: cape ENABLED (blue base, red trim, emblem on back), '
    'no hat, no glasses (Clark Kent has glasses but Superman does not).\n'
    '  * Spider-Man / Batman: cape ENABLED Batman (black/dark base); '
    'Spider-Man NO cape but full-head mask -> hat="accent" style="helmet".\n'
    '  * Harry Potter: hat="dark" style="hair" (dark hair), '
    'glasses="trim" style="round", cape ENABLED with dark base.\n'
    '  * A knight: hat="accent" style="helmet"; a wizard: cape ENABLED; '
    'a casual girl with long hair: hat="dark" style="hair".\n'
    '  * Never invent a cape/hat/glasses for a character known not to have '
    'them (e.g. Ultraman Tiga has none) — but DO add them when canonical.\n'
    '- OUTER LAYER (the second, slightly larger skin layer) = hats, hair, '
    'jackets, sleeves, pants, glasses, cuffs. Drawn on top of the base layer; '
    'transparent parts reveal the base:\n'
    '  * hat: "hair" for hair/hood/long hair, "cap" for a peaked cap, '
    '"helmet" for a full face-covering helmet/mask; hatTrim = visor/hairband.\n'
    '  * jacket/sleeves/pants: color only when the character wears an outer '
    'coat / long sleeves / over-pants; otherwise "none".\n'
    '  * glasses: "trim" (or any dark color) when the character wears glasses; '
    'glassesStyle round/square/visor. Lens centers stay transparent so the '
    'eyes show through.\n'
    '  * cuffs: color for a distinct wrist band/sleeve cuff; otherwise "none".\n'
    '- CAPE is a SEPARATE 64x32 texture, not part of the skin UV. Set '
    '"cape.enabled": true only for characters canonically wearing a cape '
    '(Superman, Batman, wizards, dracula, knights with cloaks). The cape is '
    'rendered behind the player; "base" is the main color, "trim" the edge, '
    '"emblem" a centered back symbol, "style" plain/border/emblem.\n'
    '- PNG preview shows: head with eyes/crest/hat/glasses, torso with chest '
    'plate, striped arms/legs, outer hat/jacket/sleeves/cuffs, and a separate '
    'cape texture. Design for that.\n'
    '- Respect body type if stated (slim = narrower, but the JSON is the same).';

/// 配方生成异常。
class RecipeGenException implements Exception {
  final String message;
  const RecipeGenException(this.message);

  @override
  String toString() => message;
}

/// 从图像 API 配置构造 chat 配置（复用扩写器推导逻辑）。
PromptExpandConfig recipeChatConfig(ImageApiConfig cfg, String model) =>
    PromptExpandConfig.fromImageApi(cfg, modelOverride: model);

/// 用文本模型给角色名生成 JSON 皮肤配方。
Future<SkinRecipe> generateRecipe(
  ImageApiConfig cfg,
  String character, {
  required String model,
  bool slim = false,
  http.Client? client,
  Duration timeout = const Duration(seconds: 90),
}) async {
  final chatCfg = recipeChatConfig(cfg, model);
  if (!chatCfg.configured) {
    throw const RecipeGenException('配写服务未配置：请先填写图像 API Key。');
  }
  final t = character.trim();
  if (t.isEmpty) throw const RecipeGenException('角色描述为空。');

  final body = jsonEncode({
    'model': chatCfg.model,
    'messages': [
      {'role': 'system', 'content': kRecipeGenSystem},
      {
        'role': 'user',
        'content': 'Character to design as a Minecraft pixel skin: $t'
            '${slim ? '\nBody type: female, slim (Alex) model.' : '\nBody type: male, classic (Steve) model.'}',
      },
    ],
    // 低温度让配色/结构稳定，避免旗舰模型自由发挥破坏 JSON。
    'temperature': 0.3,
    'max_tokens': 1200,
  });
  final effectiveClient = client ?? newHttpClient();
  http.Response resp;
  try {
    resp = await effectiveClient
        .post(
          Uri.parse('${chatCfg.baseUrl}/chat/completions'),
          headers: {
            'Content-Type': 'application/json',
            'Authorization': 'Bearer ${chatCfg.apiKey}',
          },
          body: body,
        )
        .timeout(timeout);
  } on http.ClientException catch (e) {
    throw RecipeGenException('配方接口网络错误：$e');
  }
  if (resp.statusCode < 200 || resp.statusCode >= 300) {
    String detail = utf8.decode(resp.bodyBytes, allowMalformed: true);
    try {
      final m = jsonDecode(detail);
      if (m is Map && m['error'] is Map && m['error']['message'] is String) {
        detail = m['error']['message'] as String;
      }
    } catch (_) {}
    throw RecipeGenException(
      '配方接口失败（${resp.statusCode}）：${detail.length > 160 ? detail.substring(0, 160) : detail}',
    );
  }
  // 按 UTF-8 解码字节（不依赖响应头的 charset），避免中文角色名乱码。
  final bodyText = utf8.decode(resp.bodyBytes, allowMalformed: true);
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
  final first = choices.first;
  final msg = first is Map ? first['message'] : null;
  final content = msg is Map ? msg['content'] : null;
  if (content is! String || content.trim().isEmpty) {
    throw const RecipeGenException('配方接口返回内容为空。');
  }
  try {
    return parseRecipeResponse(content);
  } on FormatException catch (e) {
    throw RecipeGenException('模型返回的配方不是合法 JSON：$e');
  }
}
