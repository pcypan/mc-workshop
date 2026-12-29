part of 'recipe_generator.dart';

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

/// 把「已从提示词移除、由渲染侧固定」的字段统一注入，再顺手挑花纹色。
///
/// **为什么要这个函数**：2026-12-10 把 `shading` / `trimOutline` /
/// `legs.base` / `patternColor` 四类字段从配方提示词里移除了——实测它们
/// 在 146 个真实配方里取值恒定（shading 全 ramp、trimOutline 全 true、
/// legs.base 全 cloth、patternColor 全 accent2），已经不再表达任何决策，
/// 留着只占模型的输出预算。
///
/// 但「不移除渲染行为」是前提：字段不写，就必须在这里补上恒定的正确值。
/// 不能靠 `SkinRecipe` 的默认值——它的默认是 flat/base，那是历史语义，
/// 大量最小配方与测试以它为基准，改默认值会引发大面积静默变化。
///
/// 顺序要求：先注入恒定字段，再挑花纹色（挑色要看 base 与 palette）。
SkinRecipe normalizeRenderFields(SkinRecipe r) {
  final json = r.toJson();

  // ramp 着色：不写就等于平涂，皮肤会塌成 8–12 色的色板。
  json['shading'] = 'ramp';

  // 衣服色底盘：body.base / arms.base / legs.base 三个字段实测在 208 个配方里
  // 恒定写成同一个「衣服色」，已经从提示词移除，这里补回来。
  //
  // 但不能无条件覆盖：`Emberfist Fighter` 把 body.base 写成 `skin`（裸露上身，
  // 胸口另给了具体 hex），那是**真实决策**。所以规则是「缺失或为占位符时才填」，
  // 并且按 body.base → arms.base → legs.base 的顺序推导，保证三者一致。
  //
  // 也不硬编码 'cloth'：cloth 是模型自起的材质色名，别的调色板不一定有。
  // 只有三个部位都没给出有效值时，才落到 'cloth' 这个约定俗成的布料色名。
  final body = json['body'] as Map<String, dynamic>;
  final arms = json['arms'] as Map<String, dynamic>;
  final legs = json['legs'] as Map<String, dynamic>;
  final palette = (json['palette'] as Map?) ?? const <String, dynamic>{};

  // 色名必须真的能在调色板里解析。否则 `parseRecipeColor` 会静默回退成中性灰
  // （#808080 / #969CA6），画面上表现为「整身衣服是灰的」——2026-12-12 实测：
  // 96 份新配方里 94 份把衣服色写成 `cloth`，而提示词改版后模型不再定义
  // cloth 键，这批皮肤的衣服全部灰掉。这不是配色偏好问题，是无效引用。
  bool resolvable(String v) =>
      v.startsWith('#') ||
      kDefaultPalette.containsKey(v) ||
      palette.containsKey(v);

  String? valid(Object? v) {
    if (v is! String || v.isEmpty || v == 'base') return null;
    if (!resolvable(v)) return null;
    return v;
  }

  // 推导「衣服色」时不能拿 body.base 当唯一来源：它可能被写成 `skin`
  // （裸露上身，如 Emberfist Fighter），那是个特例，不该传染给四肢。
  // 所以先看 arms/legs 有没有给出色名，都没有才回落到 body.base。
  //
  // 兜底色两级：palette 真有 `cloth` 就继续用（模型自起的布料键）；
  // 否则用调色板主色 `base`——它一定存在，且就是角色主色，比灰色兜底合理。
  final fallbackBase = resolvable('cloth') ? 'cloth' : 'base';
  final limbGiven = valid(arms['base']) ?? valid(legs['base']);
  final bodyBase = valid(body['base']) ?? limbGiven ?? fallbackBase;
  final limbBase =
      limbGiven ?? (bodyBase == 'skin' ? fallbackBase : bodyBase);

  body['base'] = bodyBase;
  arms['base'] = valid(arms['base']) ?? limbBase;
  legs['base'] = valid(legs['base']) ?? limbBase;

  // 侧面 / 下摆与主体同色 = 模型根本没做分区决策（v13 删掉 body.base 一类
  // 字段后，模型经常把 base/side/lower 一起填成 'base'），结果整身一块色，
  // 100 张新配方里 22 张明度标准差低于真人下限。
  //
  // 真人皮肤几乎总有「同一色族、侧面/下摆暗一档」的分区，这里按主体明度
  // 补一档：主体偏亮就用 dark（压下去做出褶皱/阴影），主体本身已经偏暗就
  // 反向用 light（否则 4 张深色街头角色会整身塌成近黑）。
  double lumOf(String name) {
    final hex = name.startsWith('#')
        ? name
        : ((palette[name] ?? kDefaultPalette[name]) as String? ?? '');
    final argb = parseRecipeColor(hex).toARGB32();
    final r = (argb >> 16) & 0xFF, g = (argb >> 8) & 0xFF, b = argb & 0xFF;
    return (0.299 * r + 0.587 * g + 0.114 * b) / 255.0;
  }

  String? shadePair(Object? v, String main) {
    if (v is! String || v != main || !resolvable(main)) return null;
    final pick = lumOf(main) >= 0.42 ? 'dark' : 'light';
    return resolvable(pick) ? pick : null;
  }

  body['side'] = shadePair(body['side'], bodyBase) ?? body['side'];
  body['lower'] = shadePair(body['lower'], bodyBase) ?? body['lower'];
  arms['side'] = shadePair(arms['side'], arms['base'] as String) ?? arms['side'];
  legs['side'] = shadePair(legs['side'], legs['base'] as String) ?? legs['side'];

  // 小件与徽记抢同一个位置（徽记 2×2 在 (3,3)，纽扣在 col4 row2/4/6），
  // 满幅花纹也会把小件淹掉。躯干正面只有 8×12，这两个组合必须互斥。
  final det = body['detail'];
  if (det is String && det != 'none' && det.isNotEmpty) {
    final emblem = body['emblem'];
    final pat = body['pattern'];
    final heavyPattern =
        pat is String && const ['checker', 'plaid', 'diamond'].contains(pat);
    if ((emblem is String && emblem != 'none') || heavyPattern) {
      body['detail'] = 'none';
    }
  }

  // trimOutline 恒为 true：外层描一圈深色轮廓，是「像成品」的关键之一。
  final outer = json['outer'] as Map<String, dynamic>;
  outer['trimOutline'] = true;

  // cuffStyle 由袖长推导（短袖/无色时硬置 none），其余尊重模型给的值。
  //
  // **依据（196 份配方实测，读的是 wrapper 里的 recipe 而不是外层）**：
  //   cuffStyle = band 166 / none 30 / frill 0
  //   armStyle  = full 131 / sleeve 62 / short 2 / auto 1
  //   cuffs 色  = 有 140 / none 56
  // 也就是说 `frill` 从没被用过；而 `none` 被用了 30 次，其中 **13 份仍然
  // 给了袖口色**，绘制侧却把 none 和 band 走成同一条实心带分支 —— 这 13 份
  // 明明写了"不要袖口"，画面上却有一圈袖口。
  //
  // 所以这里只做两件「模型没在决定、但结果是错的」的推导，不去覆盖模型的
  // 真实选择：
  //   1. 有效袖长是 short → none（短袖上没有可收的袖口）；
  //   2. 袖口色缺失/无效 → none（没有颜色可画）；
  //   3. 其余保持模型给的值（band/none/frill），缺省 band。
  //
  // 只推导数据，不改提示词里的槽位表述（本阶段硬约束）。
  String effArmStyle() {
    final a = outer['armStyle'];
    if (a is String && a.isNotEmpty && a != 'auto') return a;
    final g = outer['garmentStyle'];
    if (g is String && g == 'short') return 'short';
    // garmentStyle 的 full/outline/open/auto 在绘制侧都落到长袖（sleeve/实心）。
    return 'sleeve';
  }

  final cuffColor = outer['cuffs'];
  final cuffColorOk = cuffColor is String &&
      cuffColor.isNotEmpty &&
      cuffColor != 'none' &&
      resolvable(cuffColor);
  final givenStyle = outer['cuffStyle'];
  if (effArmStyle() == 'short' || !cuffColorOk) {
    outer['cuffStyle'] = 'none';
  } else if (givenStyle == 'none' || givenStyle == 'frill') {
    outer['cuffStyle'] = givenStyle;
  } else {
    outer['cuffStyle'] = 'band';
  }

  // recess 恒为 1.9：外层壳的凹凸放大系数。
  //
  // **为什么移出提示词（2026-12-11）**：208 份开发期配方里 **100% 缺失**，
  // schema 示例又把值写死成 1.9，等于模型从来没做过这个决策。
  // `tools/verify_recess_range.dart` 量化了它的真实取值空间（196 份配方）：
  //   1.0 → 32.14% / 1.3 → 32.29% / 1.6 → 32.37% / **1.9 → 32.73%** / 2.4 → 32.73%
  // 即从历史行为 1.0 抬到 1.9 只换来 **+0.59pp** 的层次，且 1.9 之后已饱和
  // （sculpt = 0.40*recess 被 clamp 到 1.6）。它不是「有取舍的决策」，
  // 而是一条单调爬到饱和的曲线 —— 留着占模型输出预算不划算。
  //
  // 为什么不是 1.0：源码注释里的四组对照（`Output/_outer_variants.html`）
  // 实测 1.9 配合 edgeLight 观感最好（头部邻差 +43%、躯干 +56%），
  // 1.0 只是历史行为。实测这 30 份配方在 1.0 vs 1.9 下有 11692 个像素不同，
  // 说明它**确实在改变画面**，只是方向单一（越陡越有体积，直到饱和）。
  outer['recess'] = 1.9;

  // v12 异色瞳：只给一只眼等于配置不全，两只都清空回退到 eye。
  //
  // 半残的异色瞳在游戏里读作「一只眼睛坏了」，比不画异色更糟。而模型很爱
  // 只填一个槽（因为描述里常说「左眼泛着金光」），所以这里必须强制成对。
  final head = json['head'] as Map<String, dynamic>;
  String pickHead(String k, String def) {
    final v = head[k];
    return (v is String && v.isNotEmpty) ? v : def;
  }

  final hl = pickHead('eyeColorL', 'none');
  final hr = pickHead('eyeColorR', 'none');
  if (hl == 'none' || hr == 'none') {
    head['eyeColorL'] = 'none';
    head['eyeColorR'] = 'none';
  }
  // 眼睛本身是 none（eyeStyle=none，没有眼睛可画）时，异色瞳无从谈起。
  if (pickHead('eyeStyle', 'detailed') == 'none') {
    head['eyeColorL'] = 'none';
    head['eyeColorR'] = 'none';
    head['pupilStyle'] = 'auto';
    head['eyeShape'] = 'auto';
  }
  // 面罩（visor）是整条横带，没有"左右眼"概念，异色瞳与瞳孔样式一律失效。
  if (pickHead('eyeStyle', 'detailed') == 'visor') {
    head['eyeColorL'] = 'none';
    head['eyeColorR'] = 'none';
    head['pupilStyle'] = 'auto';
  }

  // 花纹色：按与底色的区分度自动挑，只处理已启用纹样的部位。
  for (final part in ['body', 'arms', 'legs']) {
    final map = json[part] as Map<String, dynamic>;
    if ((map['pattern'] as String? ?? 'none') == 'none') continue;
    final baseName = map['base'] as String? ?? 'base';
    final picked = pickPatternColorName(
      r.palette,
      baseName: baseName,
      current: map['patternColor'] as String? ?? 'accent',
    );
    map['patternColor'] = picked;
  }

  // 披风：只要启用了，就必须有可辨识的中央徽记。
  //
  // `border` / `plain` 在 64×32 披风上只画一条边或一片纯色，进游戏读作
  // 「披风没加载」。2026-12-12 从扩写重生成的 96 份配方里有 39 份是
  // border+none——`border` 是合法设计，但空徽记不是，这里统一升到 emblem。
  // 模型给的 emblem 色名同样要过 resolvable：自定义材质名解析不到会变灰块。
  final cape = json['cape'] as Map<String, dynamic>;
  normalizeCapeFields(cape,
      resolvable: resolvable, fallbackEmblem: 'glow');
  return SkinRecipe.fromJson(json);
}

/// 只规范化**披风**相关字段，不碰皮肤本体。
///
/// 抽出来是为了给「只重绘披风、不动皮肤」的场景用：
/// [normalizeRenderFields] 会顺带改 `shading` / `body.side` / `body.lower` /
/// `outer.trimOutline` 等一大票皮肤字段，那些改动属于画风演进，不该在只修
/// 披风缺陷时被带上。
///
/// 规则与 [normalizeRenderFields] 里的披风段完全一致：
/// 启用披风就强制 `style = emblem`，并保证 `emblem` 可解析（否则用兜底色）。
///
/// [resolvable] 判断色名能否在调色板里解析；不传则只认 `#hex` 与非空串。
void normalizeCapeFields(
  Map<String, dynamic> cape, {
  bool Function(String v)? resolvable,
  String fallbackEmblem = 'glow',
}) {
  if (cape['enabled'] != true) return;
  bool ok(String v) => resolvable == null
      ? (v.isNotEmpty)
      : (v.isNotEmpty && resolvable(v));
  final em = cape['emblem'];
  final emOk = em is String && em.isNotEmpty && em != 'none' && ok(em);
  cape['style'] = 'emblem';
  cape['emblem'] = emOk ? em : fallbackEmblem;
}
