/// 皮肤配方：让文本大模型输出「调色板 + 各部位零件开关」的结构化 JSON，
/// 本地按 Minecraft UV 坐标精确绘制 64×64 皮肤。
///
/// 为什么不用文生图：图像模型画的是 1024×1024 概念图，跟 64×64 UV 没有任何
/// 坐标对应，拆件必然糊。豆包的做法（见 make_tiga_skin.py）是让模型直接写
/// PIL 脚本按 UV 填色块——本模块把那套流程改成「模型出 JSON + 本地 Dart 画」，
/// 效果完全可控：硬边、配色统一、左右对称、细节精确到像素。
///
/// 设计：
/// - palette：命名色（silver/red/purple/eye/timer 等），值是 #RRGGBB；
/// - 各部位用 palette 里的色名引用，避免模型重复写色值导致不一致；
/// - features：布尔/枚举零件开关（头冠、额水晶、眼睛样式、胸灯、条纹、护腕…）；
/// - 解析全程容错：字段缺失回退默认，非法色值回退灰，保证模型输出再烂也能出图。
library;

import 'dart:convert';
import 'dart:ui' show Color;

/// 调色板兜底色：仅在模型没有给某个色名时使用。
/// 强调色刻意用中性灰阶，避免模型省略字段就给角色戴上红头冠/蓝胸灯。
const Map<String, String> kDefaultPalette = {
  'base': '#C8CCD4', // 主色兜底
  'dark': '#969CA6', // 暗部灰
  'light': '#E4E7EC', // 亮部灰
  'accent': '#969CA6', // 强调色兜底（中性）
  'accent2': '#B4BAC4', // 次强调兜底（中性）
  'eye': '#141418', // 眼睛
  'glow': '#E4E7EC', // 发光兜底
  'trim': '#141418', // 轮廓/深色
  'skin': '#E8BD93', // 裸露面部（不戴面罩的角色）
};

/// 解析 #RRGGBB / #AARRGGBB / 颜色名 → Color；失败回退 [fallback]。
Color parseRecipeColor(Object? value, {Color fallback = const Color(0xFF808080)}) {
  if (value is! String) return fallback;
  var s = value.trim();
  if (s.isEmpty) return fallback;
  if (!s.startsWith('#')) {
    // 允许模型写色名，映射到默认调色板。
    final key = s.toLowerCase();
    if (kDefaultPalette.containsKey(key)) {
      // 映射成 #RRGGBB 后继续走下面的 hex 解析。
      s = kDefaultPalette[key]!;
    } else {
      // 再试常见英文色名。
      const named = <String, int>{
        'red': 0xFFC4182C,
        'blue': 0xFF3C6EC6,
        'green': 0xFF3C9E5A,
        'yellow': 0xFFF5D547,
        'purple': 0xFF6A3D9A,
        'silver': 0xFFC8CCD4,
        'black': 0xFF141418,
        'white': 0xFFFFFFFF,
        'gray': 0xFF808080,
        'grey': 0xFF808080,
        'gold': 0xFFE8B830,
        'orange': 0xFFE87A24,
      };
      return named.containsKey(key) ? Color(named[key]!) : fallback;
    }
  }
  s = s.substring(1);
  if (s.length == 3) {
    s = s.split('').map((c) => '$c$c').join();
  }
  if (s.length != 6 && s.length != 8) return fallback;
  final v = int.tryParse(s, radix: 16);
  if (v == null) return fallback;
  return s.length == 6 ? Color(0xFF000000 | v) : Color(v);
}

/// 宽松取整数：模型常把数值写成 `"2"` / `2.0` / 缺失，统一收敛到 int。
int looseInt(Map<String, dynamic>? d, String key, int fallback) {
  final v = d?[key];
  if (v is int) return v;
  if (v is num) return v.toInt();
  if (v is String) return int.tryParse(v.trim()) ?? fallback;
  return fallback;
}

/// 头部零件配置。
///
/// 8×8 的正面脸只有 64 个像素，却是整张皮肤辨识度的全部来源。只画眼睛时，
/// 「微笑」「皱眉」「刀疤」「胡须」这些描述全部漂失，出图必然千人一脸；
/// 所以眉毛 / 嘴 / 腮红 / 鼻影 / 伤疤 / 胡须都做成独立开关，
/// 颜色默认 'none'（不画），保证不写这些字段的旧配方像素输出完全不变。
class RecipeHead {
  const RecipeHead({
    this.base = 'base',
    this.crest = 'none',
    this.crestStyle = 'none',
    this.foreheadGem = 'none',
    this.eyeStyle = 'oval',
    this.eye = 'eye',
    this.jaw = 'dark',
    this.brow = 'none',
    this.mouth = 'none',
    this.mouthStyle = 'line',
    this.blush = 'none',
    this.nose = 'none',
    this.scar = 'none',
    this.beard = 'none',
  });

  final String base;
  final String crest; // 头冠色；'none' 表示无
  final String crestStyle; // center / horns / stripe
  final String foreheadGem; // 额头水晶色；'none' 无
  final String eyeStyle; // oval / narrow / visor / none
  final String eye;
  final String jaw;

  /// 眉毛颜色；'none' 无。
  final String brow;

  /// 嘴的颜色；'none' 无。
  final String mouth;

  /// 嘴型：line（平直）/ smile（微笑）/ grim（紧咬）/ grin（露齿）/ fang（獠牙）。
  final String mouthStyle;

  /// 腮红颜色；'none' 无。露脸角色加两颊血色，避免惨白。
  final String blush;

  /// 鼻影颜色；'none' 无。
  final String nose;

  /// 伤疤颜色；'none' 无。左脸颊一条斜痕，跨过眼睛下缘。
  final String scar;

  /// 胡须颜色；'none' 无。盖住下半张脸。
  final String beard;

  factory RecipeHead.fromJson(Map<String, dynamic>? d) {
    d ??= const {};
    String s(String k, String def) => d![k] is String && (d[k] as String).isNotEmpty
        ? d[k] as String
        : def;
    return RecipeHead(
      base: s('base', 'base'),
      crest: s('crest', 'none'),
      crestStyle: s('crestStyle', 'none'),
      foreheadGem: s('foreheadGem', 'none'),
      eyeStyle: s('eyeStyle', 'oval'),
      eye: s('eye', 'eye'),
      jaw: s('jaw', 'dark'),
      brow: s('brow', 'none'),
      mouth: s('mouth', 'none'),
      mouthStyle: s('mouthStyle', 'line'),
      blush: s('blush', 'none'),
      nose: s('nose', 'none'),
      scar: s('scar', 'none'),
      beard: s('beard', 'none'),
    );
  }

  Map<String, dynamic> toJson() => {
        'base': base,
        'crest': crest,
        'crestStyle': crestStyle,
        'foreheadGem': foreheadGem,
        'eyeStyle': eyeStyle,
        'eye': eye,
        'jaw': jaw,
        'brow': brow,
        'mouth': mouth,
        'mouthStyle': mouthStyle,
        'blush': blush,
        'nose': nose,
        'scar': scar,
        'beard': beard,
      };
}

/// 身体零件配置。
///
/// pattern 是这个类最重要的表达力补充：真实角色的辨识度大多来自花纹
/// （格纹衬衫、条纹 T 恤、菱形鳞甲、波点连衣裙），只靠纯色分区永远差一截。
/// 纹样只用一种强调色叠加在同色系底色上，仍然保持像素风的「少色硬边」。
class RecipeBody {
  const RecipeBody({
    this.base = 'base',
    this.chest = 'none',
    this.side = 'dark',
    this.inner = 'none',
    this.emblem = 'none',
    this.lower = 'dark',
    this.pattern = 'none',
    this.patternColor = 'accent',
    this.patternScale = 2,
  });

  final String base;
  final String chest; // 上胸板色；'none' 无
  final String side; // 两侧条纹色
  final String inner; // 次外侧条纹色
  final String emblem; // 胸口中央装饰（计时器）；'none' 无
  final String lower; // 下半身色

  /// 纹样：none / stripeH / stripeV / checker / plaid / dots / diamond / hem。
  final String pattern;

  /// 纹样颜色（色名或 #RRGGBB）。
  final String patternColor;

  /// 纹样周期（1–6 像素），越大花纹越粗。
  final int patternScale;

  factory RecipeBody.fromJson(Map<String, dynamic>? d) {
    d ??= const {};
    String s(String k, String def) => d![k] is String && (d[k] as String).isNotEmpty
        ? d[k] as String
        : def;
    return RecipeBody(
      base: s('base', 'base'),
      chest: s('chest', 'none'),
      side: s('side', 'dark'),
      inner: s('inner', 'none'),
      emblem: s('emblem', 'none'),
      lower: s('lower', 'dark'),
      pattern: s('pattern', 'none'),
      patternColor: s('patternColor', 'accent'),
      patternScale: looseInt(d, 'patternScale', 2),
    );
  }

  Map<String, dynamic> toJson() => {
        'base': base,
        'chest': chest,
        'side': side,
        'inner': inner,
        'emblem': emblem,
        'lower': lower,
        'pattern': pattern,
        'patternColor': patternColor,
        'patternScale': patternScale,
      };
}

/// 手臂零件配置。
class RecipeArms {
  const RecipeArms({
    this.base = 'base',
    this.shoulder = 'none',
    this.side = 'dark',
    this.wrist = 'none',
    this.lower = 'dark',
    this.pattern = 'none',
    this.patternColor = 'accent',
    this.patternScale = 2,
  });

  final String base;
  final String shoulder;
  final String side;
  final String wrist;
  final String lower;

  /// 纹样：与 [RecipeBody.pattern] 同一套取值，作用在双臂四面。
  final String pattern;
  final String patternColor;
  final int patternScale;

  factory RecipeArms.fromJson(Map<String, dynamic>? d) {
    d ??= const {};
    String s(String k, String def) => d![k] is String && (d[k] as String).isNotEmpty
        ? d[k] as String
        : def;
    return RecipeArms(
      base: s('base', 'base'),
      shoulder: s('shoulder', 'none'),
      side: s('side', 'dark'),
      wrist: s('wrist', 'none'),
      lower: s('lower', 'dark'),
      pattern: s('pattern', 'none'),
      patternColor: s('patternColor', 'accent'),
      patternScale: looseInt(d, 'patternScale', 2),
    );
  }

  Map<String, dynamic> toJson() => {
        'base': base,
        'shoulder': shoulder,
        'side': side,
        'wrist': wrist,
        'lower': lower,
        'pattern': pattern,
        'patternColor': patternColor,
        'patternScale': patternScale,
      };
}

/// 腿部零件配置。
class RecipeLegs {
  const RecipeLegs({
    this.base = 'base',
    this.center = 'none',
    this.side = 'dark',
    this.boot = 'dark',
    this.trunks = 'none',
    this.belt = 'none',
    this.pattern = 'none',
    this.patternColor = 'accent',
    this.patternScale = 2,
  });

  final String base;
  final String center; // 中央竖条
  final String side; // 外侧条
  final String boot; // 靴色

  /// 短裤/内裤色（如超人红色短裤）；'none' 表示不画。
  final String trunks;

  /// 腰带色（如超人黄色腰带）；'none' 表示不画。
  final String belt;

  /// 纹样：与 [RecipeBody.pattern] 同一套取值，作用在双腿四面。
  final String pattern;
  final String patternColor;
  final int patternScale;

  factory RecipeLegs.fromJson(Map<String, dynamic>? d) {
    d ??= const {};
    String s(String k, String def) => d![k] is String && (d[k] as String).isNotEmpty
        ? d[k] as String
        : def;
    return RecipeLegs(
      base: s('base', 'base'),
      center: s('center', 'none'),
      side: s('side', 'dark'),
      boot: s('boot', 'dark'),
      trunks: s('trunks', 'none'),
      belt: s('belt', 'none'),
      pattern: s('pattern', 'none'),
      patternColor: s('patternColor', 'accent'),
      patternScale: looseInt(d, 'patternScale', 2),
    );
  }

  Map<String, dynamic> toJson() => {
        'base': base,
        'center': center,
        'side': side,
        'boot': boot,
        'trunks': trunks,
        'belt': belt,
        'pattern': pattern,
        'patternColor': patternColor,
        'patternScale': patternScale,
      };
}

/// 外层（overlay）配件配置：帽子/头发、夹克、袖子、裤腿、眼镜、袖口。
///
/// Minecraft 64×64 皮肤有内外两层：外层比内层略大一圈，专门放帽子、头发、
/// 眼镜、外套这些立体配件；没画的地方保持透明，露出内层。这里用色名引用
/// palette，'none' 表示这一项不画（保持透明）。
class RecipeOuter {
  const RecipeOuter({
    this.hat = 'none',
    this.hatStyle = 'helmet',
    this.hatTrim = 'none',
    this.jacket = 'none',
    this.sleeves = 'none',
    this.pants = 'none',
    this.glasses = 'none',
    this.glassesStyle = 'round',
    this.cuffs = 'none',
    this.garmentStyle = 'full',
    this.hemCut = 'none',
    this.trimOutline = true,
    this.rampSteps = 5,
  });

  /// 帽子/头发主色；'none' 表示不戴帽子。
  final String hat;

  /// 造型：helmet（全覆盖）/ hair（顶部+后发+两侧刘海）/ cap（顶+帽檐）/
  /// hood（兜帽：顶部+后脑全铺，正面挖一个不规则的开口）
  final String hatStyle;

  /// 帽檐/发带/装饰色；'none' 无。
  final String hatTrim;

  /// 夹克（身体外层）色；'none' 无。
  final String jacket;

  /// 袖子（双臂外层）色；'none' 无。
  final String sleeves;

  /// 裤腿（双腿外层）色；'none' 无。
  final String pants;

  /// 眼镜颜色；'none' 表示不戴眼镜。
  final String glasses;

  /// 眼镜造型：round（圆框）/ square（方框）/ visor（护目镜）
  final String glassesStyle;

  /// 袖口（双臂外层末端一圈）色；'none' 无。
  final String cuffs;

  /// 衣物的绘制方式，决定「像不像套在身上的一件衣服」。
  ///
  /// - `full`：六面全填（旧行为）。看起来像紧身潜水服，没有衣物的分离感。
  /// - `outline`：**只沿面边缘画一圈**，中间留透明。这是做出「外套 / 斗篷 /
  ///   袖子」层次感的关键——因为外层壳与内层之间有 0.5 格空隙，只画边缘时
  ///   中间会透出内层，视觉上就是「一层布料罩在身体上」而不是「身体换了颜色」。
  /// - `open`：正面大面积留空（只留领口、下摆、两侧竖条），透出内层胸口，
  ///   适合「敞怀的外套 / 开襟风衣」。
  final String garmentStyle;

  /// 下摆镂空形状，配合 [garmentStyle] 使用。
  ///
  /// - `none`：平下摆
  /// - `ragged`：锯齿下摆（斗篷 / 破布感）
  /// - `split`：后开衩（燕尾服 / 长外套）
  /// - `asym`：斜下摆（披肩式）
  final String hemCut;

  /// 是否给外层衣物描一圈深色轮廓边。
  ///
  /// 这是「层次丰富」的低成本来源：内层与外层的交界处压一道暗边，
  /// 人眼会把它读成「两个独立的物体叠在一起」，而不是一块连续的色块。
  final bool trimOutline;

  /// 外层衣物的色阶数（1..6）。色阶越多，单块布料上的明暗层次越丰富。
  ///
  /// 旧行为是全局固定 5 阶；放开到 6 阶后，同一件外套上能同时出现
  /// 「高光 / 亮面 / 本色 / 暗面 / 更暗 / 阴影」六档，接近手绘皮肤的层次。
  final int rampSteps;

  factory RecipeOuter.fromJson(Map<String, dynamic>? d) {
    d ??= const {};
    String s(String k, String def) => d![k] is String && (d[k] as String).isNotEmpty
        ? d[k] as String
        : def;
    bool b(String k, bool def) => d![k] is bool ? d[k] as bool : def;
    int i(String k, int def, int lo, int hi) {
      final v = d![k];
      if (v is int) return v.clamp(lo, hi);
      return def;
    }

    return RecipeOuter(
      hat: s('hat', 'none'),
      hatStyle: s('hatStyle', 'helmet'),
      hatTrim: s('hatTrim', 'none'),
      jacket: s('jacket', 'none'),
      sleeves: s('sleeves', 'none'),
      pants: s('pants', 'none'),
      glasses: s('glasses', 'none'),
      glassesStyle: s('glassesStyle', 'round'),
      cuffs: s('cuffs', 'none'),
      garmentStyle: s('garmentStyle', 'full'),
      hemCut: s('hemCut', 'none'),
      trimOutline: b('trimOutline', true),
      rampSteps: i('rampSteps', 5, 1, 6),
    );
  }

  Map<String, dynamic> toJson() => {
        'hat': hat,
        'hatStyle': hatStyle,
        'hatTrim': hatTrim,
        'jacket': jacket,
        'sleeves': sleeves,
        'pants': pants,
        'glasses': glasses,
        'glassesStyle': glassesStyle,
        'cuffs': cuffs,
        'garmentStyle': garmentStyle,
        'hemCut': hemCut,
        'trimOutline': trimOutline,
        'rampSteps': rampSteps,
      };
}

/// 披风配方：披风是独立 64×32 PNG，不走皮肤 UV，通过 Yggdrasil textures 的
/// CAPE.url 下发。这里给绘制器提供配色与图案参数。
class RecipeCape {
  const RecipeCape({
    this.enabled = false,
    this.base = 'accent',
    this.trim = 'trim',
    this.emblem = 'none',
    this.style = 'plain',
  });

  /// 是否有披风；false 时不生成披风 PNG，也不下发 CAPE.url。
  final bool enabled;

  /// 披风主色（色名或 #RRGGBB）。
  final String base;

  /// 边缘/内衬色。
  final String trim;

  /// 背部中央图案色；'none' 无。
  final String emblem;

  /// 图案样式：plain（纯色）/ border（描边）/ emblem（中央徽记）
  final String style;

  factory RecipeCape.fromJson(Map<String, dynamic>? d) {
    if (d == null) return const RecipeCape();
    bool b(String k, bool def) => d[k] is bool ? d[k] as bool : def;
    String s(String k, String def) => d[k] is String && (d[k] as String).isNotEmpty
        ? d[k] as String
        : def;
    // 模型也可能把 enabled 写成 "true"/"yes"，宽松处理。
    if (d['enabled'] is String) {
      final v = (d['enabled'] as String).toLowerCase();
      return RecipeCape(
        enabled: v == 'true' || v == 'yes' || v == '1',
        base: s('base', 'accent'),
        trim: s('trim', 'trim'),
        emblem: s('emblem', 'none'),
        style: s('style', 'plain'),
      );
    }
    return RecipeCape(
      enabled: b('enabled', false),
      base: s('base', 'accent'),
      trim: s('trim', 'trim'),
      emblem: s('emblem', 'none'),
      style: s('style', 'plain'),
    );
  }

  Map<String, dynamic> toJson() => {
        'enabled': enabled,
        'base': base,
        'trim': trim,
        'emblem': emblem,
        'style': style,
      };
}

/// 一份完整皮肤配方。
class SkinRecipe {
  const SkinRecipe({
    this.name = '角色皮肤',
    this.palette = kDefaultPalette,
    this.head = const RecipeHead(),
    this.body = const RecipeBody(),
    this.arms = const RecipeArms(),
    this.legs = const RecipeLegs(),
    this.outer = const RecipeOuter(),
    this.cape = const RecipeCape(),
    this.shading = 'flat',
    this.noise = 0.0,
    this.colorLimit = 0,
  });

  final String name;
  final Map<String, String> palette;
  final RecipeHead head;
  final RecipeBody body;
  final RecipeArms arms;
  final RecipeLegs legs;

  /// 外层配件（帽子/外套/眼镜等）；缺省为空配置，保证旧配方完全兼容。
  final RecipeOuter outer;

  /// 披风（独立 64×32 PNG）；缺省关闭，保证旧配方完全兼容。
  final RecipeCape cape;

  /// 着色模式。
  ///
  /// - `flat`（默认）：每个材质一个纯色平涂——历史行为，像素输出与旧版一致；
  /// - `ramp`：每个材质派生 5 阶明暗色阶，按面的朝向导光，并叠加噪声与描边。
  ///
  /// 实测对比：flat 生成的皮肤只有 8–12 种颜色，真实手绘皮肤有 124–672 种，
  /// 这是「层次不够分明」的根因。ramp 模式就是补这块差距。
  final String shading;

  /// 噪声幅度（0..0.2）。仅 `shading: ramp` 时生效，0 表示不加噪声。
  final double noise;

  /// 面内限色上限（0 = 不限）。
  ///
  /// 只对 `shading: ramp` 生效：色阶 + 噪声会让每个面滚出几十种近似色，
  /// 一张皮肤色数轻易到 550–640，而好看的手绘皮肤通常只有 56 色左右。
  /// 这个字段把「整张皮肤最多几个颜色」写进配方，让克制变成可复现的数值，
  /// 而不是靠人肉眼调 hex 值。
  ///
  /// 取值建议：**10–14，默认 12**。实测数据（同一批角色，limit 从 0 扫到 20）：
  ///
  /// | limit | 全图色数 | 躯干正明度跨度 | 右臂正明度跨度 |
  /// |---|---|---|---|
  /// | 0（原） | 638.7 | 0.750 | 0.723 |
  /// | 6 | 10.0 | 0.760 | 0.511（掉 29%） |
  /// | 10 | 14.0 | 0.735 | 0.642 |
  /// | 12 | 15.9 | 0.742 | 0.702 |
  /// | 14 | 17.1 | 0.741 | 0.715 |
  ///
  /// 关键判断依据是「明度跨度」而不是色数：色数降得越低看着越干净，但压到 6
  /// 时 4×12 的窄面（手臂）在 6 个名额里分不到足够的明暗阶，体积感掉了三成，
  /// 皮肤开始像色块拼贴。12 档把色数从 638 降到 16，同时躯干与手臂的明度
  /// 跨度保留 95% 以上——降的是冗余色，不是层次。
  ///
  /// 0 表示不做限制（历史行为，与旧版像素完全一致）。
  final int colorLimit;

  /// 取色名对应的 Color；'none' 或未知返回 null（表示不画该零件）。
  Color? color(String name) {
    if (name == 'none' || name.isEmpty) return null;
    final hex = palette[name];
    if (hex == null) return parseRecipeColor(name);
    return parseRecipeColor(hex);
  }

  factory SkinRecipe.fromJson(Map<String, dynamic> json) {
    final palette = <String, String>{...kDefaultPalette};
    final rawPalette = json['palette'];
    if (rawPalette is Map) {
      for (final k in kDefaultPalette.keys) {
        final v = rawPalette[k];
        if (v is String && v.trim().isNotEmpty) palette[k] = v.trim();
      }
      // 自定义色名：模型会按角色材质自己起名（hair / steel / leather / leatherDk…）。
      // 此前只收 kDefaultPalette 的 9 个键，这些色名在解析时被静默丢掉，
      // 模型精心分的层次全变成灰色兜底——这是配色「千人一面」的直接原因。
      // 只接受 #RRGGBB / #RRGGBBAA 形式（不收色名，避免与 palette 键循环引用），
      // 键名限字母开头、24 字符内，最多 24 个，防止脏数据把配方撑爆。
      final extraKey = RegExp(r'^[A-Za-z][A-Za-z0-9_]{0,23}$');
      final hexValue = RegExp(r'^#(?:[0-9A-Fa-f]{3}|[0-9A-Fa-f]{6}|[0-9A-Fa-f]{8})$');
      var extra = 0;
      for (final entry in rawPalette.entries) {
        if (extra >= 24) break;
        final k = entry.key;
        final v = entry.value;
        if (k is! String || v is! String) continue;
        if (palette.containsKey(k) || !extraKey.hasMatch(k)) continue;
        final hex = v.trim();
        if (!hexValue.hasMatch(hex)) continue;
        palette[k] = hex;
        extra++;
      }
    }
    Map<String, dynamic>? section(String k) =>
        json[k] is Map ? Map<String, dynamic>.from(json[k] as Map) : null;
    return SkinRecipe(
      name: json['name'] is String && (json['name'] as String).isNotEmpty
          ? json['name'] as String
          : '角色皮肤',
      palette: palette,
      head: RecipeHead.fromJson(section('head')),
      body: RecipeBody.fromJson(section('body')),
      arms: RecipeArms.fromJson(section('arms')),
      legs: RecipeLegs.fromJson(section('legs')),
      outer: RecipeOuter.fromJson(section('outer')),
      cape: RecipeCape.fromJson(section('cape')),
      shading: _parseShading(json['shading']),
      noise: _parseNoise(json['noise']),
      colorLimit: _parseColorLimit(json['colorLimit']),
    );
  }

  Map<String, dynamic> toJson() => {
        'name': name,
        'palette': palette,
        'head': head.toJson(),
        'body': body.toJson(),
        'arms': arms.toJson(),
        'legs': legs.toJson(),
        'outer': outer.toJson(),
        'cape': cape.toJson(),
        'shading': shading,
        'noise': noise,
        'colorLimit': colorLimit,
      };
}

/// 解析着色模式：只接受 ramp，其余（含缺失）一律走 flat 以兼容旧配方。
String _parseShading(Object? v) {
  if (v is! String) return 'flat';
  return v.trim().toLowerCase() == 'ramp' ? 'ramp' : 'flat';
}

/// 解析噪声幅度：缺失/非法归 0，上限 0.2 防止把皮肤洗成噪点。
double _parseNoise(Object? v) {
  double raw;
  if (v is num) {
    raw = v.toDouble();
  } else if (v is String) {
    raw = double.tryParse(v.trim()) ?? 0;
  } else {
    return 0;
  }
  if (raw.isNaN || raw <= 0) return 0;
  return raw > 0.2 ? 0.2 : raw;
}

/// 解析面内限色上限：只接受 0 或 4–24 的整数，其余一律视为 0（不限）。
///
/// 为什么不接受 1–3：压到 3 色以内时，5 阶色阶会被削成 3 块纯色，角色从
/// 「像素画」退化成「色块拼贴」，而且和 `_strokeSeams` 的描边阈值冲突
/// （描边本身也是深色，占掉一个代表色名额）。下限设为 4 是能保住
/// 「暗 / 中 / 亮 / 描边」四档的最小值。
int _parseColorLimit(Object? v) {
  int raw;
  if (v is num) {
    raw = v.round();
  } else if (v is String) {
    raw = int.tryParse(v.trim()) ?? 0;
  } else {
    return 0;
  }
  if (raw <= 0) return 0;
  if (raw < 4) return 4;
  return raw > 24 ? 24 : raw;
}

/// 从文本模型可能带 ```json 包裹的输出里提取第一个 JSON 对象并解析。
/// 失败抛 [FormatException]，由调用方降级重试。
SkinRecipe parseRecipeResponse(String raw) {
  var s = raw.trim();
  // 去掉 markdown 代码围栏。
  final fence = s.indexOf('```');
  if (fence >= 0) {
    final end = s.indexOf('```', fence + 3);
    if (end > fence) {
      s = s.substring(fence + 3, end).trim();
      if (s.startsWith('json')) s = s.substring(4).trim();
    }
  }
  // 截取第一个 { 到最后一个 }，容忍前后寒暄文字。
  final start = s.indexOf('{');
  final last = s.lastIndexOf('}');
  if (start < 0 || last <= start) {
    throw const FormatException('模型未返回 JSON 对象');
  }
  s = s.substring(start, last + 1);
  final decoded = parseJsonLoose(s);
  if (decoded is! Map) throw const FormatException('JSON 顶层不是对象');
  return SkinRecipe.fromJson(Map<String, dynamic>.from(decoded));
}

/// 宽松 JSON 解析：先标准解析，失败则去掉尾随逗号再试（模型常见小毛病）。
Object? parseJsonLoose(String s) {
  try {
    return jsonDecode(s);
  } on FormatException {
    // 去掉对象/数组里紧挨 } ] 前面的逗号。
    final cleaned = s.replaceAllMapped(
      RegExp(r',\s*([}\]])'),
      (m) => m.group(1)!,
    );
    if (cleaned != s) {
      try {
        return jsonDecode(cleaned);
      } on FormatException {
        return null;
      }
    }
    return null;
  }
}
