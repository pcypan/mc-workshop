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

import 'chat_completion.dart';
import 'http_client.dart' show newHttpClient;
import 'image_api.dart' show ImageApiConfig;
import 'prompt_expander.dart' show PromptExpandConfig, isWeakExpandModel;
import 'skin_recipe.dart';

/// 配方系统提示词：把 UV 零件规则讲清楚，要求输出严格 JSON。
///
/// 关键：配色必须来自用户描述；知名角色只在用户点名时用其标准配色。
/// 每个部位只给色名引用 palette，避免同一个颜色被写成多个近似 hex。
const String kRecipeGenSystem =
    'You are a Minecraft pixel skin designer. Output ONLY ONE JSON object '
    '(no markdown fence, no explanation) describing a 64x64 Steve skin '
    'using a flat-color palette and simple geometric parts.\n'
    'Schema (all color fields are palette key names or "#RRGGBB" or "none"):\n'
    '{\n'
    '  "name": "character name",\n'
    '  "palette": {"base":"#RRGGBB","dark":"#RRGGBB","light":"#RRGGBB",'
    '"accent":"#RRGGBB","accent2":"#RRGGBB","eye":"#RRGGBB",'
    '"glow":"#RRGGBB","trim":"#RRGGBB","skin":"#RRGGBB"},\n'
    '  "head": {"base":"base","crest":"accent|none",'
    '"crestStyle":"center|horns|stripe|none","foreheadGem":"glow|none",'
    '"eyeStyle":"oval|narrow|visor|none","eye":"eye","jaw":"dark",'
    '"brow":"dark|none","mouth":"dark|none",'
    '"mouthStyle":"line|smile|grim|grin|fang","blush":"none",'
    '"nose":"dark|none","scar":"none","beard":"none"},\n'
    '  "body": {"base":"base","chest":"accent|none","side":"accent2",'
    '"inner":"accent|none","emblem":"glow|none","lower":"dark",'
    '"pattern":"none|stripeH|stripeV|checker|plaid|dots|diamond|hem",'
    '"patternColor":"accent2|none","patternScale":2},\n'
    '  "arms": {"base":"base","shoulder":"accent|none","side":"accent2|none",'
    '"wrist":"accent|none","lower":"dark",'
    '"pattern":"none|stripeH|stripeV|checker|plaid|dots|diamond|hem",'
    '"patternColor":"accent2|none","patternScale":2},\n'
    '  "legs": {"base":"base","center":"accent|none","side":"accent2|none",'
    '"boot":"dark","trunks":"accent|none","belt":"accent2|none",'
    '"pattern":"none|stripeH|stripeV|checker|plaid|dots|diamond|hem",'
    '"patternColor":"accent2|none","patternScale":2},\n'
    '  "outer": {"hat":"base|accent|dark|none",'
    '"hatStyle":"helmet|hair|cap","hatTrim":"accent|none",'
    '"jacket":"base|accent|none","sleeves":"base|accent|none",'
    '"pants":"base|accent|none","glasses":"trim|none",'
    '"glassesStyle":"round|square|visor","cuffs":"accent|none"},\n'
    '  "cape": {"enabled":true|false,"base":"accent|none",'
    '"trim":"trim|none","emblem":"glow|none","style":"plain|border|emblem"},\n'
    '  "shading": "ramp",\n'
    '  "noise": 0.07\n'
    '}\n'
    'SHADING: always set "shading":"ramp" and "noise" 0.05–0.10.\n'
    'ramp makes the renderer derive a 5-step light/dark ramp per material and '
    'light the six faces by orientation (top brightest, sides darkest), plus a '
    'little material grain. This is what gives skins depth; flat output looks '
    'like a single-color paint bucket. Use higher noise (0.08–0.10) for cloth '
    'and fur, lower (0.04–0.06) for metal and glass.\n'
    'Because ramp generates the shades automatically, you do NOT need to list '
    'dark/light variants of every material yourself — one #RRGGBB per material '
    'is enough. Still fill dark/light (they frame the outline and jaw).\n'
    'V9 PALETTE BLUEPRINT (write the palette BEFORE the parts, with 10+ keys):\n'
    'The 9 built-in keys are only the MINIMUM. Define extra role-named '
    'material shades as #RRGGBB and reuse them, never repeat raw hex in parts:\n'
    '  base   = main garment/armor color (the biggest area)\n'
    '  dark   = base darkened ~25% (sides, lower, boots)\n'
    '  light  = base lightened ~25% (top, highlights)\n'
    '  accent = main trim color (neckline, shoulder, belt)\n'
    '  accent2= secondary trim / shadow trim (side panels, cuffs)\n'
    '  eye    = eye color; glow = emblem/timer emissive color\n'
    '  trim   = the darkest outline color; skin = exposed face\n'
    '  EXTRA (role-named, at least 2): skinShade = face shadow ~15% darker\n'
    '  than skin (jaw/nose), hair = actual hair color (brow + outer.hat),\n'
    '  plus one shade per distinct material (steel/leather/fabric/silk…).\n'
    'A typical strong palette has 11–14 keys. Referencing roles by name is '
    'what keeps the 4-step ladder consistent across head/body/arms/legs.\n'
    'Rules:\n'
    '- Base/dark/light are the main suit color and its shading; '
    'accent is the main trim color; accent2 is the secondary side color. '
    'skin is the exposed face color when the hero does not wear a mask.\n'
    '- FOUR-TONE LIGHTNESS LADDER (the #1 rule of community-rated skins): '
    'head.base is SKIN (or the helmet color); body.base / arms.base / legs.base '
    'are the CLOTHING color and must be set — never leave them "none". '
    'Torso is one step darker than the head, arms/legs one step darker than '
    'the torso, boots the deepest. Use dark/light shades for side/lower/boot '
    'so the four parts separate in GRAYSCALE, not just by hue. '
    'Use accent/accent2 only when the user described an accent color or a '
    'signature mark. NEVER inject red, purple or gold into a character the '
    'user described as a single color.\n'
    '- FILL THE SEAMS — CHECKLIST, fill at least 6 of these 8 for every '
    'finished character:\n'
    '  1 body.chest (neckline / chest plate)   2 body.side + body.inner '
    '(side panels)\n'
    '  3 body.emblem (chest symbol/timer)       4 arms.shoulder (pauldrons)\n'
    '  5 arms.wrist (wrist bands)               6 legs.belt (waist)\n'
    '  7 legs.boot (boot tops)                  8 outer.cuffs (sleeve cuffs)\n'
    'A skin with most of these "none" reads as a naked mannequin — these '
    '1–2 px seams are what make a skin look finished. Add legs.trunks or a '
    'jacket when the outfit calls for them. "none" is for parts the '
    'character truly does not wear — not the default for everything.\n'
    '- Keep it FLAT and BLOCKY: few bold colors, no gradients, no textures. '
    'Think 16-bit pixel art, not realistic.\n'
    '- If and ONLY if the user named a famous character, use the canonical '
    'recognizable colors and signature marks of THAT character. Never borrow '
    'colors from a different famous character. For original characters, '
    'derive EVERY color from the description given by the user.\n'
    '- Use "none" to omit a part (e.g. a character with no chest emblem).\n'
    '- Preserve named specifics by exact type: if the user says "one mechanical '
    'arm", "a single glowing eye" or "a scar over one eye", build that specific '
    'feature; never generalize it into a plain armored hero.\n'
    '- IMPORTANT: ANALYZE THE CHARACTER and add only the accessories the user '
    'actually described. Do not blindly leave everything "none", and do not '
    'invent accessories either. Quick reference (apply ONLY when the user '
    'named that character):\n'
    '  * Superman: blue suit, red trunks/boots/cape, yellow belt and chest '
    'emblem, skin-tone face with black hair, no glasses.\n'
    '  * Spider-Man: red/blue full-head mask (hat="accent", style="helmet"), '
    'NO cape. Batman: black cape ENABLED.\n'
    '  * Harry Potter: dark hair (hatStyle="hair"), round glasses, dark cape.\n'
    '  * A knight: helmet; a wizard: cape; long hair: hatStyle="hair".\n'
    '- FACE is 8x8 = 64 pixels and it is the ONLY thing that makes a skin '
    'recognizable. A face with eyes only reads as a blank doll, so always '
    'fill brow and mouth for any visible face. mouthStyle: line (neutral), '
    'smile (friendly), grim (determined), grin (shows teeth), fang (monster). '
    'Add blush on warm living faces, nose on characters with a prominent '
    'nose, scar on battle-worn characters, beard on bearded ones. Keep them '
    '"none" behind a full-face mask / helmet (eyeStyle="visor" or '
    'outer.hat="helmet"), where they would be hidden anyway.\n'
    '- FACE WIRING: route face fields to the ROLE colors from the palette — '
    'jaw = skinShade (one step darker than skin, never a random hue), '
    'brow = hair (or dark for a mask), mouth = trim/dark, '
    'eye = a high-contrast eye color, blush = a muted warm red. '
    'A helmet/mask character with eyeStyle="visor" keeps brow/mouth/blush '
    '"none" because they would be covered; any VISIBLE face must have '
    'brow AND mouth set. Never write a raw hex in a face field when the '
    'same shade already exists as a palette key.\n'
    '- PATTERN IS OPTIONAL AND DEFAULTS TO "none". Add a pattern ONLY when '
    'the user explicitly described a fabric print or the named character has '
    'a signature one — otherwise leave ALL THREE body/arms/legs patterns as '
    '"none". Do NOT use patterns to make characters distinct: use the '
    'dark/light shades of the described base color for that. Plain armor, '
    'suits, sci-fi gear and single-color characters must stay pattern-free. '
    'When a print IS described, map it: plaid = lumberjack / kilt, '
    'stripeH = sailor shirt / tee, stripeV = pinstripe suit, checker = '
    'harlequin / knit, dots = polka dress, diamond = quilted armor / scales, '
    'hem = contrasting bottom band. Set patternColor to a shade readable '
    'against base, patternScale 2 by default (1 = fine, 4 = bold).\n'
    '- PALETTE MAY GROW: beyond the 9 named keys you may add material colors '
    'as "#RRGGBB" (e.g. "hair":"#3A2A1C", "steel":"#8A929E", '
    '"leather":"#6B4A2F"), up to 24 extra keys, lowercase names. Reference '
    'them exactly like the built-in keys — this is how you get more than 9 '
    'shades without repeating hex codes in every field.\n'
    '- SILHOUETTE FIRST: other players see the outline before any detail. '
    'Give hair/hood/hat characters outer.hat so hair wraps over the top, back '
    'and SIDES of the head — a single front fringe looks like a bald head with '
    'a sticker. A long-haired or hooded character MUST have outer.hat="hair"; '
    'a helmeted knight MUST have hatStyle="helmet". Plain bald adults are the '
    'only case for hat="none". Shrink the finished skin to 32x32 in your mind: '
    'if the profession is unreadable, fix the silhouette before adding pixels.\n'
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
    '"cape.enabled": true ONLY when the description explicitly names a cape, '
    'cloak, mantle or back garment — this applies to ORIGINAL characters '
    'too, not only famous ones. Examples: "red cape", "flowing crimson cape '
    'from the shoulders", "wizard cloak". NEVER infer a cape from the '
    'character name or archetype: ninja, knight, wizard, pirate and samurai '
    'do NOT get a cape unless a cape is actually written in the description.\n'
    '- CAPE NEGATION IS ABSOLUTE: if the description says "no cape", '
    '"without a cape", "no cloak", "不要披风", "别加披风" or any equivalent, '
    '"cape.enabled" MUST be false — even when the archetype usually wears '
    'one, and even when an expanded description added cape words. When no '
    'cape is mentioned at all, also use false. The cape is rendered behind '
    'the player; "base" is the main color, "trim" the edge, "emblem" a '
    'centered back symbol, "style" plain/border/emblem.\n'
    '- BACK of the outfit MUST be designed: if the user described back '
    'details (cape, emblem, hood, long hair, backpack), put them into the '
    'outer layer or cape fields instead of dropping them.\n'
    '- PNG preview shows: head with eyes/crest/hat/glasses/hair, torso with '
    'chest plate and lower color blocks, arms/legs with shoulder/wrist/belt/'
    'boot seams, outer hat/jacket/sleeves/cuffs, and a separate cape texture. '
    'Design for that.\n'
    '- SELF-CHECK before emitting JSON (do it silently, do NOT print it): '
    '(1) head.base=skin/helmet while body/arms/legs.base=clothing and none '
    'of them is "none"; (2) grayscale test: head brighter than torso, '
    'torso brighter than limbs, boots darkest; (3) at least 6 of the 8 seams '
    'filled; (4) hair/hood/helmet characters have outer.hat set with the '
    'right hatStyle; (5) visible faces have brow+mouth, masked faces use '
    'visor; (6) all patterns "none" unless the user explicitly named a '
    'print; (7) every color field references a key that exists in palette; '
    '(8) cape.enabled matches the text: explicit negation = false, no '
    'mention = false, only a written cape/cloak = true, never inferred from '
    'the character type. If any check fails, fix the JSON before output.\n'
    '- Respect body type if stated (slim = narrower, but the JSON is the same).';

/// 弱模型精简版配方提示词：保留完整 schema 与核心规则，砍掉冗长示例。
///
/// 小模型（旧版 qwen / glm-4 / gpt-4o 等）上下文与指令遵循能力较弱，长提示词
/// 反而更容易让它输出非法 JSON 或漏字段；精简后只讲必守规则，稳定性优先，
/// 层次细节交给本地的同色系兜底逻辑补足。
const String kRecipeGenSystemLite =
    'You are a Minecraft pixel skin designer. Output ONLY ONE JSON object '
    '(no markdown fence, no extra text) for a 64x64 skin.\n'
    'Schema (color = palette key, "#RRGGBB", or "none"):\n'
    '{"name":"","palette":{"base":"#RRGGBB","dark":"","light":"","accent":"",'
    '"accent2":"","eye":"","glow":"","trim":"","skin":""},'
    '"head":{"base":"base","crest":"accent|none",'
    '"crestStyle":"center|horns|stripe|none","foreheadGem":"glow|none",'
    '"eyeStyle":"oval|narrow|visor|none","eye":"eye","jaw":"dark",'
    '"brow":"dark|none","mouth":"dark|none",'
    '"mouthStyle":"line|smile|grim|grin|fang","blush":"none",'
    '"nose":"dark|none","scar":"none","beard":"none"},'
    '"body":{"base":"base","chest":"accent|none","side":"accent2",'
    '"inner":"accent|none","emblem":"glow|none","lower":"dark",'
    '"pattern":"none|stripeH|stripeV|checker|plaid|dots|diamond",'
    '"patternColor":"accent2|none","patternScale":2},'
    '"arms":{"base":"base","shoulder":"accent|none","side":"accent2|none",'
    '"wrist":"accent|none","lower":"dark",'
    '"pattern":"none|stripeH|stripeV|checker|plaid|dots|diamond",'
    '"patternColor":"accent2|none","patternScale":2},'
    '"legs":{"base":"base","center":"accent|none","side":"accent2|none",'
    '"boot":"dark","trunks":"accent|none","belt":"accent2|none",'
    '"pattern":"none|stripeH|stripeV|checker|plaid|dots|diamond",'
    '"patternColor":"accent2|none","patternScale":2},'
    '"outer":{"hat":"base|accent|dark|none","hatStyle":"helmet|hair|cap",'
    '"hatTrim":"accent|none","jacket":"base|accent|none",'
    '"sleeves":"base|accent|none","pants":"base|accent|none",'
    '"glasses":"trim|none","glassesStyle":"round|square|visor",'
    '"cuffs":"accent|none"},'
    '"cape":{"enabled":true|false,"base":"accent|none","trim":"trim|none",'
    '"emblem":"glow|none","style":"plain|border|emblem"},'
    '"shading":"ramp","noise":0.07}\n'
    'Rules:\n'
    '- Always "shading":"ramp" (renderer derives a 5-step light/dark ramp per '
    'material and lights faces by orientation; flat looks like paint buckets).\n'
    '- Write 10+ palette keys, not just 9: add role shades skinShade (face '
    'shadow), hair, and one per material; reference them by key everywhere.\n'
    '- Give every visible face a brow and a mouth (a face with eyes only looks '
    'blank); jaw=skinShade, brow=hair, mouth=trim. Default pattern to "none" '
    'on body/arms/legs. Use a pattern ONLY when the user explicitly named a '
    'plaid/stripe/checker/dots print.\n'
    '- head.base = skin/helmet color; body/arms/legs.base = CLOTHING color '
    '(never "none"). Torso darker than head, limbs darker than torso, boots '
    'darkest. Use dark/light shades so parts separate in grayscale.\n'
    '- Fill the seams — at least 6 of 8: neckline(chest), side panels, emblem, '
    'shoulder, wrist, belt, boots, cuffs. All-"none" accessories look like a '
    'naked mannequin. Give hair/hood/helmet characters outer.hat so the '
    'silhouette reads at a distance.\n'
    '- Every color MUST come from the user description. A single-color character '
    'uses DARK/LIGHT shades of that color for side/lower parts; never add red, '
    'purple or gold unless described.\n'
    '- Include the accessories the user named (cape/hat/glasses/emblem); use '
    '"none" only for parts truly not worn. Keep it flat and blocky.\n'
    '- cape.enabled = true ONLY when a cape/cloak/mantle is explicitly '
    'described; "no cape"/"不要披风"/"without a cape" forces false; no '
    'mention = false. Never infer a cape from the character type.\n'
    '- Named characters use their canonical colors; original characters use only '
    'the described colors.\n'
    '- SELF-CHECK silently before output: clothing bases set, 4-step grayscale '
    'ladder, 6+ seams filled, outer.hat for hair/helmet, brow+mouth for visible '
    'faces, patterns none unless named, every color key defined, cape matches '
    'text (negation and silence both mean false).';

/// 配方生成异常。
class RecipeGenException implements Exception {
  final String message;
  const RecipeGenException(this.message);

  @override
  String toString() => message;
}

/// 明确知道标准配色的角色直接走本地模板，不再让模型自由发挥。
///
/// 用户只输入「超人 / 迪迦奥特曼」这种 canonical 角色名时，模型很容易把
/// 主色蔓延成全身纯色（超人全身红、奥特曼没有彩色计时器）。这里用 v9 标准
/// 固定配方保证标志性造型：超人蓝衣红裤黄腰带 S 徽记，奥特曼红银双色 +
/// 额头/胸口计时器 + 头部冠饰；带额外描述（如「赛博朋克超人」）时不套模板。
SkinRecipe? canonicalRecipeFor(String input) {
  final n = input.trim().toLowerCase().replaceAll(RegExp(r'[\s·・._-]+'), '');

  // —— 奥特曼系列：红银双色 + 计时器 + 头部冠饰，按 v9 接缝清单画满 ——
  final ultraman = _ultramanTemplate(n);
  if (ultraman != null) return ultraman;

  const keys = <String>{'超人', 'superman', '超人superman', '克拉克肯特', 'clarkkent'};
  if (!keys.contains(n)) return null;

  return SkinRecipe.fromJson({
    'name': '超人 Superman',
    'palette': {
      'base': '#2B5FC8', // 战衣蓝
      'dark': '#1D3F8A', // 阴影蓝
      'light': '#5B8EEA',
      'accent': '#C4182C', // 红裤/靴/披风
      'accent2': '#FFD700', // 腰带
      'eye': '#141418',
      'glow': '#FFD700', // 胸口 S 徽记
      'trim': '#141418', // 黑发/披风描边
      'skin': '#E8BD93',
    },
    'head': {
      'base': 'skin',
      'crest': 'none',
      'crestStyle': 'none',
      'foreheadGem': 'none',
      'eyeStyle': 'narrow',
      'eye': 'eye',
      'jaw': 'skin',
    },
    'body': {
      'base': 'base',
      'chest': 'none',
      'side': 'dark',
      'inner': 'none',
      'emblem': 'glow',
      'lower': 'dark',
    },
    'arms': {
      'base': 'base',
      'shoulder': 'none',
      'side': 'dark',
      'wrist': 'none',
      'lower': 'dark',
    },
    'legs': {
      'base': 'base',
      'center': 'none',
      'side': 'dark',
      'boot': 'accent',
      'trunks': 'accent',
      'belt': 'accent2',
    },
    'outer': {
      'hat': 'trim',
      'hatStyle': 'hair',
      'hatTrim': 'none',
      'jacket': 'none',
      'sleeves': 'none',
      'pants': 'none',
      'glasses': 'none',
      'glassesStyle': 'round',
      'cuffs': 'none',
    },
    'cape': {
      'enabled': true,
      'base': 'accent',
      'trim': 'trim',
      'emblem': 'glow',
      'style': 'emblem',
    },
  });
}

/// 奥特曼系列固定配方（v9 标准：11–14 角色色键 + 八项接缝填六项以上）。
/// 奥特曼是“光头 + 头部冠饰”的外星人，剪影靠 head.crest / foreheadGem 撑，
/// 所以 outer.hat 留 none 是刻意的 —— 这不是 v9 里要抓的“光秃秃普通人类”。
SkinRecipe? _ultramanTemplate(String n) {
  // 精确白名单：只认「角色名 + 奥特曼 / Ultraman」的干净输入。
  // 不能用 contains，否则「赛博朋克迪迦奥特曼」这种带风格的输入也会被套成标准造型。
  const tiga = <String>{
    '迪迦',
    '迪迦奥特曼',
    'tiga',
    'ultramantiga',
    'diga',
    '迪迦奥特曼tiga',
  };
  const zero = <String>{'赛罗', '赛罗奥特曼', 'zero', 'ultramanzero', '赛罗奥特曼zero'};
  const taro = <String>{'泰罗', '泰罗奥特曼', 'taro', 'ultramantaro', '泰罗奥特曼taro'};
  const classic = <String>{
    '奥特曼',
    'ultraman',
    '初代奥特曼',
    'ultraman初代',
    '初代',
    '鹫尾',
  };
  final Map<String, dynamic>? json;
  if (tiga.contains(n)) {
    json = _tigaRecipe;
  } else if (zero.contains(n)) {
    json = _zeroRecipe;
  } else if (taro.contains(n)) {
    json = _taroRecipe;
  } else if (classic.contains(n)) {
    json = _ultramanRecipe;
  } else {
    return null;
  }
  return SkinRecipe.fromJson(json);
}

/// 迪迦奥特曼：红 + 紫银 + 银脸，胸口蓝计时器，头部蓝鳍。
const Map<String, dynamic> _tigaRecipe = {
  'name': '迪迦奥特曼 Ultraman Tiga',
  'palette': {
    'base': '#D5DCE8',
    'dark': '#8F9BB0',
    'light': '#F2F5FA',
    'accent': '#C8102E',
    'accent2': '#7C3FA8',
    'eye': '#F5D547',
    'glow': '#35C8F0',
    'trim': '#2A2E38',
    'skin': '#D5DCE8',
    'skinShade': '#A8B2C4',
    'armor': '#B8C2D2',
    'visor': '#F2F5FA',
  },
  'head': {
    'base': 'skin',
    'crest': 'accent2',
    'crestStyle': 'center',
    'foreheadGem': 'glow',
    'eyeStyle': 'oval',
    'eye': 'eye',
    'jaw': 'skinShade',
    'brow': 'none',
    'mouth': 'none',
    'mouthStyle': 'line',
    'blush': 'none',
    'nose': 'none',
    'scar': 'none',
    'beard': 'none',
  },
  'body': {
    'base': 'base',
    'chest': 'armor',
    'side': 'accent',
    'inner': 'accent2',
    'emblem': 'glow',
    'lower': 'dark',
    'pattern': 'none',
    'patternColor': 'none',
    'patternScale': 2,
  },
  'arms': {
    'base': 'base',
    'shoulder': 'accent',
    'side': 'accent2',
    'wrist': 'armor',
    'lower': 'dark',
    'pattern': 'none',
    'patternColor': 'none',
    'patternScale': 2,
  },
  'legs': {
    'base': 'base',
    'center': 'armor',
    'side': 'accent',
    'boot': 'accent',
    'trunks': 'none',
    'belt': 'armor',
    'pattern': 'none',
    'patternColor': 'none',
    'patternScale': 2,
  },
  'outer': {
    'hat': 'none',
    'hatStyle': 'helmet',
    'hatTrim': 'none',
    'jacket': 'none',
    'sleeves': 'none',
    'pants': 'none',
    'glasses': 'none',
    'glassesStyle': 'round',
    'cuffs': 'accent',
  },
  'cape': {'enabled': false},
  // 奥特曼四款同样走色阶着色，否则全身只有 11–12 色、明度层次不足，
  // 与其余内置皮肤的画法不一致（体检会判「颜色过少」）。
  'shading': 'ramp',
  'noise': 0.06,
};

/// 赛罗奥特曼：红银 + 金色头镖（horns）+ 蓝色眼睛。
const Map<String, dynamic> _zeroRecipe = {
  'name': '赛罗奥特曼 Ultraman Zero',
  'palette': {
    'base': '#D8DEE8',
    'dark': '#8C97AB',
    'light': '#F3F6FB',
    'accent': '#C8102E',
    'accent2': '#E8B830',
    'eye': '#4FC3F7',
    'glow': '#35C8F0',
    'trim': '#242A34',
    'skin': '#D8DEE8',
    'skinShade': '#A6B0C2',
    'armor': '#BCC6D6',
    'gold': '#E8B830',
  },
  'head': {
    'base': 'skin',
    'crest': 'gold',
    'crestStyle': 'horns',
    'foreheadGem': 'glow',
    'eyeStyle': 'oval',
    'eye': 'eye',
    'jaw': 'skinShade',
    'brow': 'none',
    'mouth': 'none',
    'mouthStyle': 'line',
    'blush': 'none',
    'nose': 'none',
    'scar': 'none',
    'beard': 'none',
  },
  'body': {
    'base': 'base',
    'chest': 'armor',
    'side': 'accent',
    'inner': 'gold',
    'emblem': 'glow',
    'lower': 'dark',
    'pattern': 'none',
    'patternColor': 'none',
    'patternScale': 2,
  },
  'arms': {
    'base': 'base',
    'shoulder': 'gold',
    'side': 'accent',
    'wrist': 'armor',
    'lower': 'dark',
    'pattern': 'none',
    'patternColor': 'none',
    'patternScale': 2,
  },
  'legs': {
    'base': 'base',
    'center': 'armor',
    'side': 'accent',
    'boot': 'accent',
    'trunks': 'none',
    'belt': 'gold',
    'pattern': 'none',
    'patternColor': 'none',
    'patternScale': 2,
  },
  'outer': {
    'hat': 'none',
    'hatStyle': 'helmet',
    'hatTrim': 'none',
    'jacket': 'none',
    'sleeves': 'none',
    'pants': 'none',
    'glasses': 'none',
    'glassesStyle': 'round',
    'cuffs': 'gold',
  },
  'cape': {'enabled': false},
  // 奥特曼四款同样走色阶着色，否则全身只有 11–12 色、明度层次不足，
  // 与其余内置皮肤的画法不一致（体检会判「颜色过少」）。
  'shading': 'ramp',
  'noise': 0.06,
};

/// 泰罗奥特曼：红银 + 金色奥特之角 + 手镯护腕。
const Map<String, dynamic> _taroRecipe = {
  'name': '泰罗奥特曼 Ultraman Taro',
  'palette': {
    'base': '#D2D9E6',
    'dark': '#8792A8',
    'light': '#F0F4FA',
    'accent': '#C8102E',
    'accent2': '#E8B830',
    'eye': '#F5D547',
    'glow': '#35C8F0',
    'trim': '#262B35',
    'skin': '#D2D9E6',
    'skinShade': '#A2ADBF',
    'armor': '#B4BFD0',
    'gold': '#E8B830',
  },
  'head': {
    'base': 'skin',
    'crest': 'gold',
    'crestStyle': 'center',
    'foreheadGem': 'glow',
    'eyeStyle': 'oval',
    'eye': 'eye',
    'jaw': 'skinShade',
    'brow': 'none',
    'mouth': 'none',
    'mouthStyle': 'line',
    'blush': 'none',
    'nose': 'none',
    'scar': 'none',
    'beard': 'none',
  },
  'body': {
    'base': 'base',
    'chest': 'armor',
    'side': 'accent',
    'inner': 'accent2',
    'emblem': 'glow',
    'lower': 'dark',
    'pattern': 'none',
    'patternColor': 'none',
    'patternScale': 2,
  },
  'arms': {
    'base': 'base',
    'shoulder': 'accent',
    'side': 'accent2',
    'wrist': 'gold',
    'lower': 'dark',
    'pattern': 'none',
    'patternColor': 'none',
    'patternScale': 2,
  },
  'legs': {
    'base': 'base',
    'center': 'armor',
    'side': 'accent',
    'boot': 'accent',
    'trunks': 'none',
    'belt': 'gold',
    'pattern': 'none',
    'patternColor': 'none',
    'patternScale': 2,
  },
  'outer': {
    'hat': 'none',
    'hatStyle': 'helmet',
    'hatTrim': 'none',
    'jacket': 'none',
    'sleeves': 'none',
    'pants': 'none',
    'glasses': 'none',
    'glassesStyle': 'round',
    'cuffs': 'accent',
  },
  'cape': {'enabled': false},
  // 奥特曼四款同样走色阶着色，否则全身只有 11–12 色、明度层次不足，
  // 与其余内置皮肤的画法不一致（体检会判「颜色过少」）。
  'shading': 'ramp',
  'noise': 0.06,
};

/// 初代奥特曼：经典红银，银色头鳍（stripe）+ 胸口蓝计时器。
const Map<String, dynamic> _ultramanRecipe = {
  'name': '初代奥特曼 Ultraman',
  'palette': {
    'base': '#D4DAE6',
    'dark': '#8893A8',
    'light': '#F2F5FA',
    'accent': '#C8102E',
    'accent2': '#B0BACB',
    'eye': '#F5D547',
    'glow': '#35C8F0',
    'trim': '#252A34',
    'skin': '#D4DAE6',
    'skinShade': '#A4AEC0',
    'armor': '#B8C2D2',
    'silver': '#E6EAF2',
  },
  'head': {
    'base': 'skin',
    'crest': 'silver',
    'crestStyle': 'stripe',
    'foreheadGem': 'glow',
    'eyeStyle': 'oval',
    'eye': 'eye',
    'jaw': 'skinShade',
    'brow': 'none',
    'mouth': 'none',
    'mouthStyle': 'line',
    'blush': 'none',
    'nose': 'none',
    'scar': 'none',
    'beard': 'none',
  },
  'body': {
    'base': 'base',
    'chest': 'armor',
    'side': 'accent',
    'inner': 'accent2',
    'emblem': 'glow',
    'lower': 'dark',
    'pattern': 'none',
    'patternColor': 'none',
    'patternScale': 2,
  },
  'arms': {
    'base': 'base',
    'shoulder': 'accent',
    'side': 'accent2',
    'wrist': 'armor',
    'lower': 'dark',
    'pattern': 'none',
    'patternColor': 'none',
    'patternScale': 2,
  },
  'legs': {
    'base': 'base',
    'center': 'armor',
    'side': 'accent',
    'boot': 'accent',
    'trunks': 'none',
    'belt': 'silver',
    'pattern': 'none',
    'patternColor': 'none',
    'patternScale': 2,
  },
  'outer': {
    'hat': 'none',
    'hatStyle': 'helmet',
    'hatTrim': 'none',
    'jacket': 'none',
    'sleeves': 'none',
    'pants': 'none',
    'glasses': 'none',
    'glassesStyle': 'round',
    'cuffs': 'accent',
  },
  'cape': {'enabled': false},
  // 奥特曼四款同样走色阶着色，否则全身只有 11–12 色、明度层次不足，
  // 与其余内置皮肤的画法不一致（体检会判「颜色过少」）。
  'shading': 'ramp',
  'noise': 0.06,
};

/// 模型把整套内层都写成同一个色时，强制补出暗部/强调色分区。
/// 只处理「几乎全是同色」的退化配方，正常配方原样返回。
SkinRecipe ensureInnerDetail(SkinRecipe r) {
  int? argb(String? name) {
    if (name == null || name.isEmpty || name == 'none') return null;
    return r.color(name)?.toARGB32();
  }

  final partColors = <String?>[
    r.body.base,
    r.body.chest,
    r.body.side,
    r.body.inner,
    r.body.lower,
    r.arms.base,
    r.arms.shoulder,
    r.arms.side,
    r.arms.wrist,
    r.arms.lower,
    r.legs.base,
    r.legs.center,
    r.legs.side,
    r.legs.boot,
  ];
  final distinct = partColors.map(argb).whereType<int>().toSet();
  if (distinct.length > 2) return r;

  final json = r.toJson();
  final palette = Map<String, String>.from(json['palette'] as Map);
  final base = argb('base') ?? 0xFFC8CCD4;

  if (argb('dark') == null || argb('dark') == base) {
    palette['dark'] = _shadeHex(base, 0.62);
  }
  // 模型把强调色写成主色（用户想要纯色造型）时，不再硬塞红/黄；
  // 改为主色的同色系提亮/压暗，保证层次又不篡改用户配色。
  final accentNow = parseRecipeColor(palette['accent'] ?? '').toARGB32();
  if (argb('accent') == null || accentNow == base) {
    palette['accent'] = _liftHex(base);
  }
  final accent2Now = parseRecipeColor(palette['accent2'] ?? '').toARGB32();
  final accentAfter = parseRecipeColor(palette['accent'] ?? '').toARGB32();
  if (argb('accent2') == null ||
      accent2Now == base ||
      accent2Now == accentAfter) {
    palette['accent2'] = _shadeHex(base, 0.78);
  }
  json['palette'] = palette;

  void ensureField(String section, String field, String value) {
    final map = json[section] as Map<String, dynamic>;
    final cur = map[field] as String?;
    if (cur == null || cur.isEmpty || cur == 'none' || argb(cur) == base) {
      map[field] = value;
    }
  }

  ensureField('body', 'side', 'dark');
  ensureField('body', 'inner', 'accent');
  ensureField('body', 'lower', 'dark');
  ensureField('arms', 'shoulder', 'accent');
  ensureField('arms', 'side', 'dark');
  ensureField('arms', 'lower', 'dark');
  ensureField('legs', 'center', 'accent');
  ensureField('legs', 'side', 'dark');
  ensureField('legs', 'boot', 'dark');

  return SkinRecipe.fromJson(json);
}

/// 披风关键词（中英文，小写匹配）。命中即认为角色该有披风。
/// 扩写后的英文描述里常见 cape / cloak / mantle；中文输入常见 披风 / 斗篷。
const List<String> _capeKeywords = [
  'cape',
  'cloak',
  'mantle',
  'shawl',
  'robe',
  'gown',
  '披风',
  '斗篷',
  '披肩',
  '风衣',
  '长袍',
  '袍角',
  '袍子',
];

/// 明确拒绝披风的说法（中英文）。命中即强制关闭，优先于任何肯定关键词。
/// 注意「不要披风」里也含「披风」，所以否定判定必须先于肯定判定。
const List<String> _capeNegationKeywords = [
  'no cape',
  'without a cape',
  'without cape',
  'no cloak',
  'without a cloak',
  'not wearing a cape',
  '不要披风',
  '别加披风',
  '不带披风',
  '没有披风',
  '无披风',
  '不要斗篷',
  '不带斗篷',
  '没有斗篷',
];

/// 披风颜色词 → #RRGGBB。用于模型漏写 cape 时按描述补一个合理主色，
/// 避免退回中性灰 accent（那样披风等于没有辨识度）。
const Map<String, String> _capeColorWords = {
  'crimson': '#C4182C',
  'scarlet': '#C4182C',
  'red': '#C4182C',
  'ruby': '#C4182C',
  'blue': '#2B5FC8',
  'navy': '#1D3F8A',
  'golden': '#E8B830',
  'gold': '#E8B830',
  'yellow': '#E8B830',
  'purple': '#6A3D9A',
  'violet': '#6A3D9A',
  'black': '#141418',
  'white': '#E4E7EC',
  'silver': '#C8CCD4',
  'green': '#2E8B57',
  'emerald': '#2E8B57',
};

/// 用角色描述双向兜底判定披风。
///
/// 根因一：cape 是配方 JSON 的最后一个字段，模型经常漏写、写成 false、或
/// 在 max_tokens 处被截断——扩写里明明写了 crimson cape，游戏里却没有。
/// 根因二：反过来模型也会凭角色原型脑补披风（忍者/火焰战士），用户明写
/// 「不要披风」照样输出 true。纯提示词约束实测 20 条仍有 3 条偏差，所以
/// 在解析层做确定性兜底：
///   1. 描述含明确否定 → 强制关闭（优先于一切肯定词）；
///   2. 描述含披风/袍类关键词 → 强制开启并按颜色词补主色；
///   3. 其余情况信任模型输出。
SkinRecipe ensureCapeFromDescription(SkinRecipe r, String description) {
  final text = description.toLowerCase();

  // 否定优先：含「不要披风」也含「披风」，必须先判否定再判肯定。
  if (_capeNegationKeywords.any(text.contains)) {
    if (!r.cape.enabled) return r;
    final json = r.toJson();
    final cape = Map<String, dynamic>.from(json['cape'] as Map)
      ..['enabled'] = false;
    json['cape'] = cape;
    return SkinRecipe.fromJson(json);
  }

  if (r.cape.enabled) return r;
  if (!_capeKeywords.any(text.contains)) return r;

  final json = r.toJson();
  final palette = Map<String, String>.from(json['palette'] as Map);
  final cape = Map<String, dynamic>.from(json['cape'] as Map);

  // 从描述里找披风颜色词（取最靠近 cape/cloak 的一个即可，简单起见取首个命中）。
  String? describedColor;
  for (final entry in _capeColorWords.entries) {
    if (text.contains(entry.key)) {
      describedColor = entry.value;
      break;
    }
  }
  if (describedColor != null) {
    // 直接写 #RRGGBB：color() 支持 hex 字面量，且不污染 palette
    // （fromJson 只收 kDefaultPalette 的键，自定义色名会在往返中丢失）。
    cape['base'] = describedColor;
  } else {
    // 没写颜色：用 accent，但若它是中性灰兜底则换成醒目的深红，保证看得见。
    final accent = palette['accent'] ?? '';
    if (accent.isEmpty || accent.toUpperCase() == '#969CA6') {
      cape['base'] = '#C4182C';
    } else {
      cape['base'] = 'accent';
    }
  }
  // 描述提到徽记/太阳/S 标志时用 emblem 样式，否则描边款更有辨识度。
  if (text.contains('emblem') ||
      text.contains('symbol') ||
      text.contains('sun') ||
      text.contains('徽') ||
      text.contains('标志')) {
    cape['style'] = 'emblem';
    if (cape['emblem'] == 'none' || cape['emblem'] == null) {
      cape['emblem'] = 'glow';
    }
  } else if (cape['style'] == 'plain') {
    cape['style'] = 'border';
  }
  cape['enabled'] = true;

  json['palette'] = palette;
  json['cape'] = cape;
  return SkinRecipe.fromJson(json);
}

/// 花纹关键词：用户点名这些词时才允许 body/arms/legs 带图案。
/// v9 铁律是「纹样默认全关，只有点名花纹才叠」，但模型偶尔会凭职业脑补
/// （僵尸给波点、战士给格纹），这里在解析层做确定性兜底。
const List<String> _patternKeywords = [
  'plaid',
  'checker',
  'checkered',
  'stripe',
  'striped',
  'dots',
  'polka',
  'diamond',
  'scale',
  'scales',
  'pattern',
  'ornament',
  '格纹',
  '格子',
  '条纹',
  '棋盘',
  '波点',
  '圆点',
  '鳞片',
  '鳞纹',
  '鳞甲',
  '龙鳞',
  '菱形',
  '花纹',
  '图案',
  '纹路',
  '带星星',
  '星星装饰',
  '印花',
];

/// 描述没点名任何花纹时，强制清空模型自行脑补的图案。
/// 只在完全没有花纹关键词时动手，避免误伤「龙鳞甲」「熔岩纹路」这类点名。
SkinRecipe ensurePatternFromDescription(SkinRecipe r, String description) {
  final text = description.toLowerCase();
  if (_patternKeywords.any(text.contains)) return r;
  final hasPattern =
      r.body.pattern != 'none' ||
      r.arms.pattern != 'none' ||
      r.legs.pattern != 'none';
  if (!hasPattern) return r;
  final json = r.toJson();
  for (final part in ['body', 'arms', 'legs']) {
    final map = json[part] as Map<String, dynamic>;
    map['pattern'] = 'none';
    map['patternColor'] = 'none';
  }
  return SkinRecipe.fromJson(json);
}

String _shadeHex(int argb, double factor) {
  final r = ((argb >> 16) & 0xFF) * factor;
  final g = ((argb >> 8) & 0xFF) * factor;
  final b = (argb & 0xFF) * factor;
  String h(num v) =>
      v.round().clamp(0, 255).toInt().toRadixString(16).padLeft(2, '0');
  return '#${h(r)}${h(g)}${h(b)}'.toUpperCase();
}

String _hexOf(int argb) =>
    '#${((argb >> 16) & 0xFF).toRadixString(16).padLeft(2, '0')}${((argb >> 8) & 0xFF).toRadixString(16).padLeft(2, '0')}${(argb & 0xFF).toRadixString(16).padLeft(2, '0')}'
        .toUpperCase();

/// 提亮主色；纯白等无法再亮时退回压暗版本，保证仍有层次。
String _liftHex(int argb) {
  final lifted = _shadeHex(argb, 1.22);
  return lifted == _hexOf(argb) ? _shadeHex(argb, 0.78) : lifted;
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

  // canonical 角色先用本地标准配方，避免模型把披风主色扩散成全身纯色。
  final preset = canonicalRecipeFor(t);
  if (preset != null) return ensureCapeFromDescription(preset, t);

  // 弱模型走精简提示词：长指令对小模型反而是干扰，容易输出非法 JSON。
  final systemPrompt = isWeakExpandModel(chatCfg.model)
      ? kRecipeGenSystemLite
      : kRecipeGenSystem;
  final body = jsonEncode({
    'model': chatCfg.model,
    'messages': [
      {'role': 'system', 'content': systemPrompt},
      {
        'role': 'user',
        'content':
            'Character to design as a Minecraft pixel skin: $t'
            '${slim ? '\nBody type: female, slim (Alex) model.' : '\nBody type: male, classic (Steve) model.'}',
      },
    ],
    // 低温度让配色/结构稳定，避免旗舰模型自由发挥破坏 JSON。
    'temperature': 0.3,
    'max_tokens': 1200,
  });
  final ownsClient = client == null;
  final effectiveClient = client ?? newHttpClient();
  http.Response resp;
  try {
    resp = await postChatCompletion(
      baseUrl: chatCfg.baseUrl,
      apiKey: chatCfg.apiKey,
      body: body,
      timeout: timeout,
      client: effectiveClient,
    );
  } on http.ClientException catch (e) {
    throw RecipeGenException('配方接口网络错误：$e');
  } finally {
    // 原先自己 new 出来的 client 从不关闭，长会话里会攒下一堆连接。
    if (ownsClient) effectiveClient.close();
  }
  if (resp.statusCode < 200 || resp.statusCode >= 300) {
    throw RecipeGenException(
      '配方接口失败（${resp.statusCode}）：${chatCompletionError(resp)}',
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
    final recipe = ensureInnerDetail(parseRecipeResponse(content));
    // 确定性兜底：披风按描述双向判定，纹样未点名则清空（防模型脑补格纹）。
    return ensureCapeFromDescription(
      ensurePatternFromDescription(recipe, t),
      t,
    );
  } on FormatException catch (e) {
    throw RecipeGenException('模型返回的配方不是合法 JSON：$e');
  }
}
