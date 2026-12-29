part of 'recipe_generator.dart';

/// 明确知道标准配色的角色直接走本地模板，不再让模型自由发挥。
///
/// 用户只输入「超人 / 迪迦奥特曼」这种 canonical 角色名时，模型很容易把
/// 主色蔓延成全身纯色（超人全身红、奥特曼没有彩色计时器）。这里用 v9 标准
/// 固定配方保证标志性造型：超人蓝衣红裤黄腰带 S 徽记，奥特曼红银双色 +
/// 额头/胸口计时器 + 头部冠饰；带额外描述（如「赛博朋克超人」）时不套模板。
///
/// 参考图路线会用到它的另一面：半身像看不到靴子/腰带时，`presetZoneColors`
/// 从这份配方里反查该角色的真实配色，当先验交给配方模型。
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
