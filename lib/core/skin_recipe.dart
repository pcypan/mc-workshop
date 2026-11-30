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

/// 调色板默认色（迪迦复合型 —— 作为兜底，也是效果基准）。
const Map<String, String> kDefaultPalette = {
  'base': '#C8CCD4', // 主银
  'dark': '#969CA6', // 暗银
  'light': '#E4E7EC', // 亮银
  'accent': '#C4182C', // 主强调（红）
  'accent2': '#6A3D9A', // 次强调（紫）
  'eye': '#F5D547', // 眼睛
  'glow': '#3EC6FF', // 发光/计时器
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

/// 头部零件配置。
class RecipeHead {
  const RecipeHead({
    this.base = 'base',
    this.crest = 'accent',
    this.crestStyle = 'center',
    this.foreheadGem = 'glow',
    this.eyeStyle = 'oval',
    this.eye = 'eye',
    this.jaw = 'dark',
  });

  final String base;
  final String crest; // 头冠色；'none' 表示无
  final String crestStyle; // center / horns / stripe
  final String foreheadGem; // 额头水晶色；'none' 无
  final String eyeStyle; // oval / narrow / visor / none
  final String eye;
  final String jaw;

  factory RecipeHead.fromJson(Map<String, dynamic>? d) {
    d ??= const {};
    String s(String k, String def) => d![k] is String && (d[k] as String).isNotEmpty
        ? d[k] as String
        : def;
    return RecipeHead(
      base: s('base', 'base'),
      crest: s('crest', 'accent'),
      crestStyle: s('crestStyle', 'center'),
      foreheadGem: s('foreheadGem', 'glow'),
      eyeStyle: s('eyeStyle', 'oval'),
      eye: s('eye', 'eye'),
      jaw: s('jaw', 'dark'),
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
      };
}

/// 身体零件配置。
class RecipeBody {
  const RecipeBody({
    this.base = 'base',
    this.chest = 'accent',
    this.side = 'accent2',
    this.inner = 'accent',
    this.emblem = 'glow',
    this.lower = 'dark',
  });

  final String base;
  final String chest; // 上胸板色；'none' 无
  final String side; // 两侧条纹色
  final String inner; // 次外侧条纹色
  final String emblem; // 胸口中央装饰（计时器）；'none' 无
  final String lower; // 下半身色

  factory RecipeBody.fromJson(Map<String, dynamic>? d) {
    d ??= const {};
    String s(String k, String def) => d![k] is String && (d[k] as String).isNotEmpty
        ? d[k] as String
        : def;
    return RecipeBody(
      base: s('base', 'base'),
      chest: s('chest', 'accent'),
      side: s('side', 'accent2'),
      inner: s('inner', 'accent'),
      emblem: s('emblem', 'glow'),
      lower: s('lower', 'dark'),
    );
  }

  Map<String, dynamic> toJson() => {
        'base': base,
        'chest': chest,
        'side': side,
        'inner': inner,
        'emblem': emblem,
        'lower': lower,
      };
}

/// 手臂零件配置。
class RecipeArms {
  const RecipeArms({
    this.base = 'base',
    this.shoulder = 'accent',
    this.side = 'accent2',
    this.wrist = 'accent',
    this.lower = 'dark',
  });

  final String base;
  final String shoulder;
  final String side;
  final String wrist;
  final String lower;

  factory RecipeArms.fromJson(Map<String, dynamic>? d) {
    d ??= const {};
    String s(String k, String def) => d![k] is String && (d[k] as String).isNotEmpty
        ? d[k] as String
        : def;
    return RecipeArms(
      base: s('base', 'base'),
      shoulder: s('shoulder', 'accent'),
      side: s('side', 'accent2'),
      wrist: s('wrist', 'accent'),
      lower: s('lower', 'dark'),
    );
  }

  Map<String, dynamic> toJson() => {
        'base': base,
        'shoulder': shoulder,
        'side': side,
        'wrist': wrist,
        'lower': lower,
      };
}

/// 腿部零件配置。
class RecipeLegs {
  const RecipeLegs({
    this.base = 'base',
    this.center = 'accent',
    this.side = 'accent2',
    this.boot = 'dark',
    this.trunks = 'none',
    this.belt = 'none',
  });

  final String base;
  final String center; // 中央竖条
  final String side; // 外侧条
  final String boot; // 靴色

  /// 短裤/内裤色（如超人红色短裤）；'none' 表示不画。
  final String trunks;

  /// 腰带色（如超人黄色腰带）；'none' 表示不画。
  final String belt;

  factory RecipeLegs.fromJson(Map<String, dynamic>? d) {
    d ??= const {};
    String s(String k, String def) => d![k] is String && (d[k] as String).isNotEmpty
        ? d[k] as String
        : def;
    return RecipeLegs(
      base: s('base', 'base'),
      center: s('center', 'accent'),
      side: s('side', 'accent2'),
      boot: s('boot', 'dark'),
      trunks: s('trunks', 'none'),
      belt: s('belt', 'none'),
    );
  }

  Map<String, dynamic> toJson() => {
        'base': base,
        'center': center,
        'side': side,
        'boot': boot,
        'trunks': trunks,
        'belt': belt,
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
  });

  /// 帽子/头发主色；'none' 表示不戴帽子。
  final String hat;

  /// 造型：helmet（全覆盖）/ hair（顶部+后发+两侧刘海）/ cap（顶+帽檐）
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

  factory RecipeOuter.fromJson(Map<String, dynamic>? d) {
    d ??= const {};
    String s(String k, String def) => d![k] is String && (d[k] as String).isNotEmpty
        ? d[k] as String
        : def;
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
      };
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
