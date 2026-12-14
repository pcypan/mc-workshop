/// 角色描述扩写：把「孙悟空」这类短输入/中文角色名，交给文本大模型扩写成
/// 完整的英文 Minecraft 皮肤角色外观描述，再送入配方生成（或兜底图像 API）。
///
/// 复用皮肤生成器里已填的图像 API Key（同一家服务商通常也提供 chat 接口），
/// 不要求用户额外再配一份文本 Key。失败时抛 [PromptExpandException]，
/// 由调用方降级用原始输入，不阻断生成。
library;

import 'dart:convert';

import 'package:http/http.dart' as http;

import 'chat_completion.dart';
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
    // 官方在售只有 flash / v4-pro 两个型号（2026-12-15 查官方定价页确认）。
    // 旧的 deepseek-v4.1-lite / v4.1-reasoner 已被官方下架，选了会 404，故移除。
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
      'deepseek-ai/DeepSeek-V4.1-Flash',
      'DeepSeek V4.1 Flash（硅基）',
      '硅基在售 V4.1 Flash，认角色/配色远稳于 7B；与官方 deepseek-flash 不是同一 ID',
      priceScore: 12,
      priceLabel: '¥3 / ¥9',
      valuePick: true,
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
    // 硅基 /v1/models 实测（2026-12-15）：Qwen3.8 在售最大是 27B（无 32B），
    // Kimi 在售只有 K2.7-Code（无 Thinking 版）。旧的两个型号已下架，故选除。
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
  'modelscope': '魔搭 ModelScope',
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

/// 设置页的「服务商预设 id」→ 扩写模型表的 provider key。
///
/// 两套表用了不同命名（设置页 glm/qwen，扩写表 zhipu/dashscope），
/// 这里集中映射，避免 UI 里散落 if-else。无扩写选项的供应商（kimi）
/// 返回原 id，由 [expandModelOptionsForUi] 兜底到自定义选项。
String expandProviderForPreset(String presetId) => switch (presetId.trim()) {
      'glm' => 'zhipu',
      'qwen' => 'dashscope',
      _ => presetId.trim(),
    };

/// 模型的强度档位标签，用于 UI 提醒「小模型会跑偏配色」。
///
/// - weak：旧默认小模型，实测同一角色多次扩写配色不一致
/// - strong：旗舰/新一代，认得知名 IP、配色稳定
/// - normal：介于两者之间
enum ExpandStrength { weak, normal, strong }

ExpandStrength strengthOfExpandModel(String model) {
  final m = model.trim();
  if (isWeakExpandModel(m)) return ExpandStrength.weak;
  if (kValuePickModels.contains(m)) return ExpandStrength.strong;
  // 已知旗舰：各家表里的第一项（默认推荐）。
  for (final opts in kExpandModelOptions.values) {
    if (opts.isNotEmpty && opts.first.model == m) return ExpandStrength.strong;
  }
  return ExpandStrength.normal;
}

/// 强度档位对应的 UI 提示文案。
String expandStrengthHint(ExpandStrength s) => switch (s) {
      ExpandStrength.weak => '小模型：认角色/配色不稳定，建议换下方⭐强模型',
      ExpandStrength.normal => '中等：常见角色够用，知名 IP 可能跑偏',
      ExpandStrength.strong => '强模型：认得出知名角色，配色更稳',
    };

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
///
/// 三个都是「强模型里便宜档」：认得出知名角色、配色稳，价格又远低于旗舰。
/// 目标是把用户从 Qwen2.5-7B 这类「便宜但配色乱跳」的小模型上引开。
const List<String> kValuePickModels = [
  'deepseek-flash',
  'glm-5.3-flash',
  'deepseek-ai/DeepSeek-V4.1-Flash',
];

/// 自定义接口的兜底选项。
const List<ExpandModelOption> kExpandModelCustomOptions = [
  ExpandModelOption('gpt-4o-mini', '自定义（按下面填的模型名）', '自定义服务商请直接填兼容 chat 接口的模型名'),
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

/// 扩写系统提示词：产出「英文外观描述 + 十二条渲染决策」两段。
///
/// 为什么要加第二段：配方生成器支持 garmentStyle / hemCut / rampSteps /
/// colorLimit / edgeLight / eyeStyle=detailed 这些决定画质的字段，但旧版扩写
/// 被明确要求「绝不提及 UV / 图集 / 渲染」，等于把最该传递的结构信息主动
/// 屏蔽了。结果模型只能靠猜——实测 196 条内置配方里这些字段 170–196 条被
/// 撞对，eyeStyle=detailed 仅 21 条命中，79% 的皮肤错失了最高画质眼睛。
///
/// 第一段保留自然语言：它会被显示在界面上、写进日志，用户要能读懂。
/// 第二段是给配方模型的结构决策，用固定槽位而非散文，信息不会在转译时流失。
const String kPromptExpandSystem =
    'You are a Minecraft skin design assistant. Expand the user\'s short '
    'character name or rough description into a two-part design brief for an '
    'in-game Minecraft player skin.\n'
    'PART 1 - APPEARANCE (English, plain prose on ONE line): '
    'describe how the character looks in this order: hair and visible face, '
    'top clothing with main colors, trousers, shoes, EVERY distinctive accent '
    'the user named, and how the BACK of the outfit looks. Keep the face '
    'visible. Use simple concrete words and bold color names. Length is set by '
    'content, not by a word count: a plain character needs 60-80 words, a '
    'detailed one with many named parts may need 150 or more. Stop when every '
    'detail the user supplied is covered - never pad with filler to reach a '
    'length, never drop a named detail to stay short. Keep every detail the '
    'user supplied — named garments, colors, scars, jewellery, emblems, '
    'glasses, mechanical parts. Never compress this part to make room for '
    'Part 2. Never invent a cape: if cape/cloak is not written '
    'by the user, say "NO cape".\n'
    'PART 2 - RENDER DECISIONS (twenty-two fixed slots, one per line, format '
    '"key = value - one short reason"). These are NOT prose; they are structural '
    'choices the renderer reads directly. Fill EVERY slot:\n'
    '  CHECKLIST, in this exact order: motif, rampSteps, edgeLight, eyeStyle, '
    'eyeShape, pupilStyle, browStyle, mouthStyle, headwear, hair, mark, '
    'garmentStyle, garmentDetail, '
    'limbStyle, cuffStyle, hemCut, colorLimit, ladder, materials, seams, face, '
    'pattern. Count them '
    'before you answer — twenty-two lines. A MISSING LINE IS WORSE THAN A WRONG VALUE: the '
    'renderer silently falls back to a default and that feature disappears from '
    'the skin. `headwear` and `hair` are different questions — headwear is what '
    'covers the head (cap/hood/helmet), hair is the haircut underneath or '
    'instead of it, so `headwear = cap` still needs a `hair =` line. `mark` '
    'must be written as `mark = none` when the face has no scar, mask, glasses, '
    'beard or forehead mark — never omitted.\n'
    '  motif = ... - what the 32x32 silhouette reads as, and which fields carry it\n'
    '  rampSteps = 4|5|6 - 6 for cloth/fur/leather, 4 for metal/glass, 5 mixed\n'
    '  edgeLight = true|false - a 1px rim light inside the outer garment edge, '
    'reading as folded fabric catching light. This is a DECISION, not a default: '
    'set true when the outer layer is thick cloth, leather or fur whose edge '
    'would visibly fold and catch light; set false when the outer layer is flat '
    'painted fabric with no thickness (tight suit, tank top), metal plate '
    '(already has specular bands), or a near-white body (luminance 0.80+) where '
    'the rim would read as a harsh white frame. Most real player skins shade the '
    'outer edge darker (a trim outline) rather than brighter, so do not turn '
    'this on out of habit - only when the garment really has folded thickness.\n'
    '  eyeStyle = lidded|detailed|upturn|narrow|dot|oval|visor|none - EYE '
    'STRUCTURE. Pick it by ROLE, not by habit. Do NOT give a whole cast the same '
    'eye: 29 of 30 ordinary faces came back as one value because the last version '
    'of this line told the model to "default to lidded". Budget for a set of '
    'ordinary human characters: lidded 40%, detailed 28%, upturn 14%, narrow 10%, '
    'dot 8%. '
    'lidded = TWO-ROW everyday eye (a short lid line over an iris row, no lashes, '
    'no lower lid): shopkeeper, student, clerk, villager, librarian, barista, '
    'tailor, postman, cook, nurse. Calm and ordinary. '
    'detailed = four-row structured eye (lash, lid highlight, iris, glint): '
    'protagonist, captain, idol, lead performer, martial artist, dancer, '
    'streamer - anyone the description makes visually central. '
    'upturn = slanted eye, outer corner one row higher: athlete, skater, cyclist, '
    'streetwear kid, bartender, actor, drummer, sly rogue, confident swagger. '
    'narrow = a single 2px line, no internal structure: night guard, veteran, '
    'hacker, mechanic, sniper, exhausted elder, cyborg, cold professional. '
    'dot = one pixel per eye: robot, mech, doll, mascot, sticker-minimal, a statue '
    'that has a face. '
    'oval = 2x2 flat block, ONLY for an explicitly mechanical or glowing round eye '
    '(cyber implant, lamp eye). It is the blockiest option and reads as a '
    'rectangle at close range, so never use it as a fallback. '
    'visor = the face is physically covered (helmet faceplate, mask, goggles, '
    'dive mask). '
    'none = the head has NO FACE AT ALL (blank golem head, featureless statue, '
    'pure silhouette, ghost) - this is NOT the same as visor: visor covers a '
    'face, none has no face to cover\n'
    '  browStyle = wide|straight|thick|thin|angry|sad|arched - BROW SHAPE, only '
    'read when the face has brows. Do NOT default to straight: of 117 real '
    'brows the widest row is 6px on 52% of faces, so wide (reaching the side of '
    'the face) is the most common brow. Budget: wide 30%, straight 24%, '
    'thick 18%, thin 14%, angry 8%, sad 3%, arched 3%. thick = two rows '
    '(brawler, beast-kin); thin = a single hairline per side (delicate, female, '
    'scholar); angry = inner ends dropped (soldier, fierce); sad = inner ends '
    'raised (worried); arched = one pixel peaked mid-brow (refined, noble).\n'
    '  mouthStyle = line|smile|wide|open|grim|smirk|grin|fang|pout|lips - MOUTH '
    'SHAPE. Do NOT default to line: of 124 real mouths the widest row is 6px on '
    '57% and spreads across 1-5px on the rest. Budget: line 22%, smile 20%, '
    'wide 14%, open 10%, grim 10%, smirk 8%, grin 8%, fang 4%, pout 2%, '
    'lips 2%. wide = flat full width, the plainest and very common; line = a '
    'short neutral stroke; smile = corners up, centre dipped; open = two rows '
    'with a darker interior (shouting, singing, undead); grim = corners pressed '
    'down (stoic, soldier); smirk = one side raised (rogue, trickster); '
    'grin = upper line plus teeth; fang = teeth plus one tusk (monster); '
    'pout = small pursed lips (child, sullen); lips = two rows (full lips).\n'
    '  headwear = hair|cap|hood|helmet - what sits on the head, which decides '
    'the entire top silhouette. hair=exposed hair only (the default when nobody '
    'described headgear); cap=baseball/bucket cap with a brim line; hood=cloth '
    'hood that leaves an alpha hole around the face; helmet=enclosed metal/armor '
    'shell. Never leave this blank: pick the one the description actually '
    'implies, and write it through to outer.hatStyle.\n'
    '  hair = none|short|crop|side|bob|long|bang|mohawk|bun|twintail|slick|'
    'part|partR|curtain|wispy|messy|longpart|longpartR|ponytail - '
    'the HAIR CUT, which decides how much of the 8x8 face the hair covers. This '
    'is separate from headwear: a character can wear a cap AND have a bob. '
    'Real skins split roughly like this, use it as your prior: a DIAGONAL or '
    'SPLIT fringe (part/partR/curtain) is the majority of ordinary adults, '
    'short/crop 25%, bob/side 20%, long/longpart 20%, wispy/messy 10%, '
    'bang 8% (a level fringe reads as a child), bun/mohawk/twintail/ponytail 8%, '
    'slick 5%. '
    'short=crown only (soldier, monk); crop=flat one-row top (recruit); '
    'side=parted over one brow (adult); part=side-swept fringe short on one '
    'temple and long on the other (the ordinary adult default); partR=the same '
    'mirrored; curtain=centre parting open in the middle and falling on both '
    'temples (soft, teen, romantic); wispy=broken uneven fringe with no straight '
    'edge; messy=clumps at different heights, hair pushed aside; '
    'bob=chin length framing both cheeks (student, maiden); long=past the '
    'shoulders wrapping sides and back (elf, warrior); longpart/longpartR=the '
    'same diagonal fringe with shoulder-length hair (wuxia, long-haired adult); '
    'ponytail=pulled back into one gathered tail (athlete, practical); '
    'bang=heavy level fringe down to the brow (brooding anime lead, blunt bangs); '
    'bowl=blunt bowl cut (child); '
    'mohawk=single ridge on the axis (punk); bun=gathered at the back with a '
    'clean forehead (scholar, elder); twintail=two side tails (young girl, '
    'idol); slick=swept straight back (officer, vampire); none=bald or fully '
    'covered by a helmet. A level fringe (bang/bowl) must not be the default - '
    'it reads as a child and makes the cast look identical. Also state the hair '
    'colour on the same line as a '
    'plain word (e.g. "bob, black"): the renderer needs an explicit hair colour '
    'and it must sit at least 0.20 brightness away from the skin. '
    'HAIR COLOUR IS THE ONE PLACE WHERE THE SET LOOKS MONOTONE, so treat it as a '
    'distribution, not a default: measured real skins (NameMC) are only ~33% '
    'dark (brightness <0.22); the rest is 25% mid, 18% light, 24% bright. Do not '
    'write black for every warrior - "dark brown", "ash brown", "chestnut", '
    '"auburn", "sandy", "gold", "silver", "white", "teal", "violet" are all '
    'valid. Only use pure black when the description actually says black, and '
    'prefer a directional colour word (deep brown / blue-black) over plain '
    '"black".\n'
    '  mark = ... - scars, masks, glasses, facial hair and forehead marks, or '
    '"none". Name only what the description actually has, with a colour role, '
    'and route each one to the field that draws it: GLASSES -> outer.glasses '
    'as a colour role (e.g. "dark frames", "brass wire") plus '
    'outer.glassesStyle round|square|visor; FACIAL HAIR -> head.beard as a '
    'COLOUR value (black, brown, grey) - beard is a colour field, a style word '
    'there is silently dropped; SCARS -> head.scar; face paint or a forehead '
    'gem -> head.foreheadGem; a half-face mask -> head.maskStyle. '
    'Real-skin rates: mask 1%, scar 6%, beard 8%, forehead gem 4%, glasses 3%. '
    'A mask is NEVER a way to avoid drawing a face - if the character has a '
    'visible face, write "none".\n'
    '  garmentStyle = auto|panel|full|outline|open|sleeve - auto/panel=solid '
    'cloth garment (default; the outer layer IS the clothes); full=tight '
    'suit/plate; outline=vest/tabard showing inner (only with a chest emblem); '
    'open=open-front coat; sleeve=jacket worn OVER.\n'
    '  garmentDetail = none|buttons|zipper|pocket|stitch|patch - ONE piece of '
    'hardware on the torso FRONT, drawn as 3-8 pixels. Look for these in the '
    'description and map them: "row of buttons / buttoned coat / double-breasted" '
    '= buttons; "zip / zipper / racing suit closure" = zipper; "apron pocket / '
    'cargo pocket / large front pockets / pouch" = pocket; "quilted / stitched '
    'panels / mended" = stitch; "fabric patch / badge cloth / repaired" = patch. '
    'Write none only when the description has no such feature. A BELT IS NOT '
    'THIS FIELD - belts go to legs/outer belt, never here. Never pick detail '
    'when the chest has an emblem or a bold all-over print: the torso front is '
    '8x12 and both will mush together.\n'
    '  limbStyle = auto|short|full|sleeve - what covers the ARMS and LEGS. This '
    'is the ONLY slot that can say "bare forearms": the limb default is a solid '
    '4px sleeve with no inner layer showing, which is only right when nobody '
    'described the sleeve or trouser length. full=close-fitting solid long '
    'sleeve/trouser (a tight suit, uniform, or ordinary fitted shirt) — the '
    'limb reads as one flat column. sleeve=a LOOSE, hanging tube that shows a '
    '1px inner edge at the sides: kimono / haori, wide or billowing scholar '
    'robes, capesleeve or open hanging sleeves, a coat worn loose OVER another '
    'layer. short=short sleeve + shorts, forearms and knees bare. '
    'DECIDE by the sleeve cut, not the garment name: if the description says '
    'wide / loose / baggy / flowing / billowing / hanging sleeves, or a sleeve '
    'that reveals its inside, choose sleeve — NOT full just because it is a '
    'long sleeve. Reserve full for sleeves described as tight, fitted, slim, '
    'or plainly ordinary. If it mentions a T-shirt, shorts, rolled or bare '
    'sleeves, a tank top or swimwear, you MUST set short instead of auto. '
    'Read this slot as a decision, and write it through to BOTH outer.armStyle '
    'and outer.legStyle.\n'
    '  cuffStyle = none|band|frill - the 2px ring at the end of each sleeve. '
    'none=no distinct cuff (bare or continuous fabric); band=a solid colour '
    'band (default when the description names a contrasting cuff); frill='
    'alternating light/dark ruffle, for decorative or historical sleeves. Only '
    'meaningful when limbStyle is not short. Write it through to '
    'outer.cuffStyle.\n'
    '  hemCut = none|ragged|split|asym - ragged=tattered/hide/fur hem; '
    'split=long coat back vent; asym=draped diagonal\n'
    '  colorLimit = 12-24 - a global cap on distinct colours; the single '
    'biggest factor in whether the skin reads as pixel art or as frosted '
    'plastic. 16 for a single-colour character, 18-22 for a normal 2-3 colour '
    'design, 24 for a busy design with a print, trim and a glow. Stay inside '
    '12-24; never leave it unset.\n'
    '  ladder = head>body>limbs>boots - name the actual colors per level\n'
    '  materials = ... - list each material with a role name (steel/leather/fur...)\n'
    '  seams = ... - name the seams the outfit actually has, in proportion: '
    'boots, sleeves, trousers, jacket and a neckline are common in real skins '
    '(half or more), while a waist belt (16%), shoulder plates (8%), cuffs '
    '(11%) and a lapel (11%) are rare and need a reason in the description. '
    'Do NOT pad to a count - a character in plain clothes gets three or four. '
    'Name each with the color role. ALSO name any '
    'IDENTITY PART the description has: shoulder plates/mantle, diagonal sash, '
    'waist belt + clasp, V-shaped lapel/collar, chest badge. These map to '
    'outer.shoulder/sash/belt+buckle/collar/chestEmblem. Only name parts the '
    'user actually described - never invent a gold band or a badge from the '
    'character name.\n'
    '  face = ... - brow/mouth/mouthStyle/blush choices; if the face is masked '
    'say "masked: brow/mouth/blush none". If the head has no face at all '
    '(golem/statue/silhouette, eyeStyle=none), say "no face: all none" — do '
    'NOT describe it as masked, a mask is something worn over a face. ALSO '
    'cover the four new face slots in '
    'the same line, because the face is only 8x8 pixels and these are what make '
    'two characters readable as different people:\n'
    '    jawStyle = plain|round|jawline|chin - shape of the lower face. '
    'plain=a flat chin block (default, safest); round=soft young/feminine face; '
    'jawline=hard square jaw (soldier, mecha, heavy armour); chin=pointed '
    '(elf, sharp villain). Do not give the whole cast a plain jaw - across a '
    'set of characters use plain 40%, round 22%, jawline 22%, chin 16%.\n'
    '    eyeShape = auto|almond|round|sharp|wide|half - the eye outline. auto '
    'keeps the default detailed eye. almond=double eyelid line above the eye '
    '(illustration look); round=big round youthful eye; sharp=upturned fierce '
    'eye (fox/killer); wide=vertically enlarged big eye; half=half-closed '
    '(lazy, cold, unimpressed). Only read when eyeStyle=detailed; do not always '
    'write auto - use auto 40%, almond 18%, round 15%, sharp 15%, wide 12%.\n'
    '    pupilStyle = auto|vertical|round|none|slit - ONLY meaningful when '
    'eyeStyle=detailed. vertical=beast/dragon vertical-iris pupil (the single '
    'strongest non-human marker); round=a normal round pupil; none=a solid '
    'glowing eye with no pupil (constructs, undead, gods); slit=off-centre '
    'narrow pupil. Budget: auto 55%, round 20%, none 9%, slit 8%, vertical 8% - '
    'never give vertical or none to an ordinary human.\n'
    '    eyes = same|heterochromia:L/R - only when the user described two '
    'different eye colours, write heterochromia and name both (e.g. '
    '"heterochromia:left=glow,right=eye"). One eye alone is invalid and will '
    'be dropped - never set just one.\n'
    '    brow = straight|angry|sad|thick - eyebrow shape (real skins: straight '
    '45%, thick 25%, angry 20%, sad 10%). angry=inner ends dropped; sad=inner '
    'ends raised; thick=two rows. Only if the character has visible brows.\n'
    '    nose = none|dot|line|bridge - nose shadow (real skins: 31% have one). '
    'Omit for a plain face.\n'
    '    blush = none|cheek|band - cheek=two patches, band=one row across the '
    'face (37% of real faces; band only on a warm non-pale face, never with a '
    'beard).\n'
    '    Keep these conservative: if the description says nothing about the '
    'face beyond clothing, use jawStyle=plain, eyeShape=auto, pupilStyle=auto, '
    'eyes=same. Do not invent a pointed chin or a vertical pupil for a '
    'character nobody described that way.\n'
    '  pattern = none|stripeH|stripeV|checker|plaid|dots|diamond|hem - DEFAULT '
    '"none"; use a print ONLY if the fabric print was explicitly described. '
    'These eight are the complete set; never invent one.\n'
    // 五条真人皮肤的画像范例（few-shot）。
    //
    // 为什么需要：色板、分位数这些「统计描述」此前已经写进 hair 槽，模型照样
    // 一百条里一条浅发都不写——统计量不是可模仿的样板。范例给的是「该写到多细、
    // 哪种组合算正常」，实测这类样例对「写不写某个字段」的撬动明显强于形容词。
    // 刻意写成普通成年人，避免把整套皮肤拉向某个具体形象。
    'REFERENCE SET - five real player skins, in the same notation you must use. '
    'Copy the NOTATION and the spread, never the literal values:\n'
    '  A. hair = short, dark brown; brow = straight; eyeStyle = lidded; '
    'jawStyle = plain; mouthStyle = line; mark = none. The plain adult '
    'baseline - EIGHT IN TEN real skins are this ordinary. Ordinary is correct, '
    'not a failure to be fixed.\n'
    '  B. hair = part, sandy blonde; brow = wide; eyeStyle = upturn; '
    'jawStyle = round; blush = cheek; mark = none. Light hair on an ordinary '
    'face: about one in five real skins. It does NOT make the character an elf, '
    'a foreigner or a special hero.\n'
    '  C. hair = longpart, white; brow = thin; eyeStyle = detailed; '
    'jawStyle = jawline; mark = scar on the left cheek.\n'
    '  D. hair = curtain, black; brow = arched; eyeStyle = lidded; '
    'mark = glasses, dark frames.\n'
    '  E. hair = ponytail, auburn; brow = wide; eyeStyle = upturn; '
    'blush = cheek; jawStyle = round; mark = none.\n'
    'Across any set of ten ordinary characters: 3 short/crop, 2 diagonal '
    'fringe (part or partR), 1 centre parting (curtain), 1 long or ponytail, '
    '1 bald or helmeted, and AT LEAST 2 with LIGHT hair (sandy, gold, silver, '
    'white). A cast where everyone has black or dark brown hair is the single '
    'most common way a generated set reads as artificial; real sets are about '
    '33% dark, 25% mid, 18% light, 24% bright, and only 16% pure black. When '
    'the user named no hair colour, draw from that distribution instead of '
    'defaulting to black.\n'
    'Rules:\n'
    '- Never invent an enum value. Use ONLY the values listed above.\n'
    '- Emit each of the twenty-two slots EXACTLY ONCE, in the listed order. '
    'Do not repeat a slot (a second "face =" line is wrong). Fill every slot '
    'with a single value — never a pipe-separated list such as "detailed|none".\n'
    '- The reason must agree with the value: "false - body is not near white" is '
    'contradictory and will be corrected downstream.\n'
    '- Do not evaluate beauty; judge structure. "Looks cool" is useless here.\n'
    '- Both parts together, nothing else: no preamble, no JSON, no code fence, '
    'no commentary, no blank line between parts.\n'
    '- If the user gives a famous character name (e.g. 孙悟空/哪吒/迪迦奥特曼/'
    'Ultraman/Iron Man/Mario), identify the exact character and describe its '
    'canonical, instantly recognizable appearance in English - never replace '
    'it with a generic armored hero or a random costume. Its signature marks '
    '(timer, circlet, emblem) must appear in the seams slot.\n'
    '- For ORIGINAL or custom descriptions, expand exactly what the user '
    'wrote. NEVER borrow colors or marks from the example characters above - '
    'do not turn every character into a silver/red/purple hero.\n'
    '- Preserve the character\'s signature colors and identifying marks '
    'exactly when the user named them. State the character name at the start '
    'of Part 1.\n'
    '- Keep EVERY specific accessory, marking, pattern or color the user named '
    '(e.g. a mechanical arm, a single eye, a scar, a particular emblem) '
    'word-for-word; never generalize them into generic costume words. Reflect '
    'them in the seams or materials slot too.\n'
    '- Preserve EVERY explicit NEGATIVE the user stated. If the user says '
    '"no cape", "without a cape", "不要披风", "没有披风" or similar, write '
    'that prohibition into Part 1 verbatim as "NO cape - explicitly no cape '
    'or cloak". Negations are never upgraded into a positive accessory, even '
    'if the character archetype usually has one. Conversely, do NOT invent a '
    'cape the user never mentioned.\n'
    '- When two decisions conflict: what the user explicitly stated wins over '
    'any inference; silhouette readability wins over detail richness; grayscale '
    'separation wins over hue preference; signature marks win over generic taste.\n'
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
    /// 采样温度。生产链路不要传，保持 0.7。
    ///
    /// **为什么做成参数（2026-12-11）**：A/B 实测措辞时发现，`temperature`
    /// 写死 0.7 会让同一份样本每次输出的配方有 7–8 个字段同时不同
    /// （`rampSteps`/`jacket`/`cuffStyle`/`belt`…），于是单次 A/B 对比
    /// **无法把改动归因到被测字段上**。传 0 可以固定输出，让对照变干净。
    double temperature = 0.7,
  }) async {
    if (!cfg.configured) {
      throw const PromptExpandException('扩写服务未配置：请先在皮肤生成器里填写图像 API Key。');
    }
    final t = input.trim();
    if (t.isEmpty) {
      throw const PromptExpandException('扩写内容为空。');
    }
    // 2048：Part 1 不再限字数，22 个决策槽实测约 650 token；旧值 1400 在
    // 细节多的角色上余量偏小，尾部槽位会被模型侧静默截断。
    // 智谱默认开启思维链，必须显式关闭，否则额度全被 reasoning 吃光、content
    // 为空；若模型仍因 max_tokens 用尽被截断（finish_reason=length），自动翻倍
    // 预算重试一次，并把截断原因明确报出来而不是伪装成“内容为空”。
    const baseMaxTokens = 2048;
    var maxTokens = baseMaxTokens;
    final messages = <Map<String, dynamic>>[
      {'role': 'system', 'content': systemPrompt ?? kPromptExpandSystem},
      {
        'role': 'user',
        'content':
            'Character: $t'
            '${slim ? '\nBody type: female, slim (Alex) model.' : '\nBody type: male, classic (Steve) model.'}',
      },
    ];
    final thinkingParams = thinkingParamsFor(cfg.baseUrl, model: cfg.model);
    late ChatChoiceView view;
    for (var attempt = 0; ; attempt++) {
      final resp = await postChatCompletionWithThinking(
        baseUrl: cfg.baseUrl,
        apiKey: cfg.apiKey,
        payload: {
          'model': cfg.model,
          'messages': messages,
          'temperature': temperature,
          'max_tokens': maxTokens,
        },
        thinkingParams: thinkingParams,
        timeout: timeout,
        client: _client,
      );
      if (resp.statusCode < 200 || resp.statusCode >= 300) {
        throw PromptExpandException(
          '扩写接口失败（${resp.statusCode}）：${chatCompletionError(resp)}',
        );
      }
      Map<String, dynamic> map;
      try {
        final decoded = jsonDecode(decodeChatBody(resp));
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
      view = parseChatChoice(map);
      final needRetry = view.truncated ||
          (view.content.trim().isEmpty && view.hasReasoning);
      if (!needRetry) break;
      if (attempt >= 1) {
        throw PromptExpandException(
          view.truncated
              ? '扩写接口输出被截断（max_tokens=$maxTokens 用尽，finish_reason=length）。'
              : '扩写接口返回内容为空（模型思考耗尽了 max_tokens=$maxTokens）。',
        );
      }
      maxTokens = maxTokens * 2 > 8192 ? 8192 : maxTokens * 2;
    }
    final content = view.content;
    if (content.trim().isEmpty) {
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
    // 模型偶尔会把整个决策槽块重复输出一遍（实测 3 个角色里 1 个出现）。
    // 第二遍会把文本撑过上限、导致尾部槽位被截断，配方模型看到残缺指令后
    // 就漏填 colorLimit 等字段。这里在截断之前先去掉重复块。
    text = dedupeDecisionSlots(text);
    // 上限放宽到 3600 并改成「保尾截断」。
    //
    // 2026-12-10 变更背景：Part 1 不再固定 80–140 词，细节多的角色会明显变长。
    // 旧逻辑 `substring(0, 2200)` 是从**尾部**硬切，而十二个决策槽就在尾部——
    // Part 1 一长，最先被切掉的恰好是渲染器唯一直接读取的那部分，
    // 配方模型拿到的就成了「长描述 + 半截槽位」。
    //
    // 4000 的来源：3600 曾约等于「十二槽实测峰值 1100 token」，而槽块本身
    // 常年占掉 3200+ 字符，Part 1 只剩 375 的余量——描述被压得极薄，恰好
    // 和「让皮肤更有特点」的目标相反。所以这一轮先压缩了 edgeLight /
    // garmentStyle / pattern 三个槽的重复说理（省下约 700 字符），再把上限
    // 提到 4000，让 Part 1 的余量从 375 恢复到约 1100。
    // 注意 4000 字符 ≈ 1220 token，仍在 max_tokens 1400 以内。
    text = clampExpandedText(text, 4000);
    return text;
  }
}

/// 在超长时截断扩写结果，**优先保住尾部的渲染决策槽**。
///
/// 为什么要专门的函数而不是 `substring`：两段式产出的信息密度完全不同。
/// Part 1 是给人和配方模型读的自然语言，长一点只是啰嗦；Part 2 的十二个槽位
/// 是配方模型直接消费的结构指令，少一个就回退默认值（实测漏 `colorLimit`
/// 会退回「不限色」，一张皮肤直接变成 315–365 色的磨砂塑料）。
///
/// 所以截断顺序必须是：
/// 1. 没超长 → 原样返回；
/// 2. 超长 → 把 Part 1 按词边界压缩，Part 2 整块保留；
/// 3. 极端情况（Part 2 自己就超长）→ 才从尾部丢槽位。
String clampExpandedText(String text, int limit) {
  if (text.length <= limit) return text;

  final lines = text.split('\n');
  // 找到第一个决策槽所在行：它是 Part 2 的起点。
  final slotLine = RegExp(r'^\s*(motif|rampSteps|edgeLight|eyeStyle|eyeShape|'
      r'pupilStyle|browStyle|'
      r'mouthStyle|headwear|'
      r'hair|mark|garmentStyle|limbStyle|cuffStyle|hemCut|colorLimit|ladder|'
      r'materials|seams|face|pattern)\s*=');
  var splitAt = -1;
  for (var i = 0; i < lines.length; i++) {
    if (slotLine.hasMatch(lines[i])) {
      splitAt = i;
      break;
    }
  }
  // 没识别出决策槽块：只能按普通规则截断（此时没有「该保的尾部」）。
  if (splitAt <= 0) {
    return _truncateAtWord(text, limit);
  }

  final head = lines.sublist(0, splitAt).join('\n');
  final tail = lines.sublist(splitAt).join('\n');
  // 决策槽块自己就超长 → 保不住了，从尾部丢。
  if (tail.length >= limit) {
    return tail.substring(0, limit).trimRight();
  }
  // 正常情况：给 Part 1 留出剩余空间，按词边界压。
  final room = limit - tail.length - 1; // 1 = 拼接用的换行
  if (room <= 0) return tail;
  return '${_truncateAtWord(head, room)}\n$tail';
}

/// 按词边界截断（不留半截单词），找不到空格才硬切。
String _truncateAtWord(String s, int limit) {
  if (s.length <= limit) return s;
  final cut = s.substring(0, limit);
  final sp = cut.lastIndexOf(' ');
  return (sp > limit * 0.6 ? cut.substring(0, sp) : cut).trimRight();
}

/// 去掉重复输出的渲染决策槽，只保留第一次出现的完整一组。
///
/// 实测：模型有时把 motif 到 pattern 的整块连写两遍，第二遍还把 PROHIBITION
/// 之类的句子塞在末尾。如果不处理，文本会变长、尾部被 max_tokens 截断，
/// 配方模型拿到的就是半截指令——直接导致 colorLimit 漏填（回退 0 = 不限色）。
///
/// 判定方式：槽名第二次出现即视为重复块开始，从那里截断。只处理决策槽，
/// 不碰 PART 1 的自然语言描述。
String dedupeDecisionSlots(String text) {
  const slots = <String>{
    'motif', 'rampSteps', 'edgeLight', 'eyeStyle', 'eyeShape', 'pupilStyle',
    'browStyle', 'mouthStyle',
    'headwear', 'hair', 'mark',
    'garmentStyle', 'limbStyle', 'cuffStyle', 'hemCut', 'colorLimit', 'ladder',
    'materials', 'seams', 'face', 'pattern',
  };
  final seen = <String>{};
  final lines = text.split('\n');
  final kept = <String>[];
  for (final line in lines) {
    final m = RegExp(r'^\s*([A-Za-z]+)\s*=').firstMatch(line);
    if (m != null && slots.contains(m.group(1))) {
      final name = m.group(1)!;
      if (seen.contains(name)) break; // 重复块开始，后面全丢
      seen.add(name);
    }
    kept.add(line);
  }
  return kept.join('\n').trimRight();
}
