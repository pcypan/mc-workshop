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
/// 按系数缩放颜色的亮度：每个 RGB 通道乘 [k]，色相与 alpha 不变。
///
/// 与「朝白混合（lighten）」的区别：乘法不会把深色料洗成灰（这正是帽顶、
/// 皮革早期踩过的坑），所以主体明暗配额统一走这一条。
Color scaleRecipeColor(Color c, double k) {
  final s = c.toARGB32();
  int ch(int shift) => (((s >> shift) & 0xFF) * k).clamp(0, 255).round();
  return Color.fromARGB(
      (s >> 24) & 0xFF, ch(16), ch(8), ch(0));
}

/// 颜色的感知明度（0..1），与 painter 的 `_lumOf` 同一套权重。
double lumOfColor(Color c) {
  final v = c.toARGB32();
  return (0.299 * ((v >> 16) & 0xFF) +
          0.587 * ((v >> 8) & 0xFF) +
          0.114 * (v & 0xFF)) /
      255;
}

/// 朝白插值，把颜色推到高光档（只升不降）。[t] 是朝白走的比例。
///
/// 与 [scaleRecipeColor] 的区别：乘法在深色上收益极低（0.1×1.6 还是暗），
/// 而高光件要的是「绝对亮度到顶」，所以走插值。0.55 时 #2F3F68 → #A2A9B8。
Color liftRecipeColor(Color c, double t) {
  final s = c.toARGB32();
  int ch(int shift) {
    final v = (s >> shift) & 0xFF;
    return (v + (255 - v) * t).clamp(0, 255).round();
  }

  return Color.fromARGB((s >> 24) & 0xFF, ch(16), ch(8), ch(0));
}

Color parseRecipeColor(Object? value, {Color fallback = const Color(0xFF808080)}) {  if (value is! String) return fallback;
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
    this.faceAccent = 'none',
    this.jawStyle = 'plain',
    this.eyeShape = 'auto',
    this.pupilStyle = 'auto',
    this.eyeColorL = 'none',
    this.eyeColorR = 'none',
    this.hairStyle = 'none',
    this.hairHex = '',
    this.hairLength = 0,
    this.hairVolume = 0,
    this.mouthWidth = 0,
    this.eyeGap = 0,
    this.maskStyle = 'none',
    this.maskColor = 'none',
    this.maskHex = '',
    this.scarStyle = 'cheekL',
    this.browStyle = 'straight',
    this.noseStyle = 'line',
    this.blushStyle = 'cheek',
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

  // —— v12 面部特征扩展：A 组（填满空白行） + B 组（眼型结构化） ——
  //
  // 设计前提：正面脸只有 8×8，每行语义写死。此前 row 9 除了 foreheadGem 的 2px
  // 全长年空着，row 14–15 被 jaw 无条件铺满 16px 纯色。这一批字段就是为了把
  // 这两块浪费掉的像素利用起来，同时给眼睛以真正的形状变化。
  //
  // **所有新字段的默认值必须让绘制分支完全短路**（'none' / 'auto' / 'plain'），
  // 这样一个旧配方解析进来，像素输出与加这批字段之前逐位相同。

  /// 面部点缀色；'none' 无。
  ///
  /// 画在 row 9（额头行）两侧，给颧骨/眉骨一副"骨相"。
  /// 这是面部唯一一条此前完全没被利用的行——除了 [foreheadGem] 占中间 2px，
  /// 其余 6px 从来不画。视觉上读作高光或阴影，用来把扁平的脸推出立体感。
  final String faceAccent;

  /// 下颌结构：plain（默认，纯色铺满）/ round / jawline / chin。
  ///
  /// row 14–15 原本被 [jaw] 无条件填满 16px 单色，是面部最大的一块"死色"。
  /// 这里在不引入新颜色的前提下（仍用 [jaw] 同一个色），只改变**形状**：
  /// 让脸的下沿不再是齐齐一条，而是有收角、有下巴。因为不涉及新色，
  /// 对 `colorLimit` 零压力。
  final String jawStyle;

  /// 眼部轮廓形状，在 [eyeStyle] 的基础上再细一层。
  ///
  /// auto（默认，完全沿用 [eyeStyle] 的历史画法）/ almond / round / sharp /
  /// wide / half. [eyeStyle] 决定"用哪套结构"（四行结构眼 / 椭圆 / 细缝 / 面罩），
  /// 本字段决定"这套结构的轮廓怎么收边"。auto 时一个像素都不额外写，
  /// 所以旧配方不受影响。
  final String eyeShape;

  /// 瞳孔样式：auto（默认）/ vertical（竖瞳）/ round / none / slit。
  ///
  /// 只在 `eyeStyle='detailed'` 时生效（那是唯一真正画出瞳孔的结构眼）。
  /// 竖瞳是兽类/龙类角色最省格子的辨识符号，此前完全没有表达途径。
  final String pupilStyle;

  /// 左眼颜色（角色自身视角的左）；'none' 表示跟随 [eye]。
  ///
  /// 与 [eyeColorR] 配合做异色瞳。只有两只眼都给出不同色时才生效，
  /// 单独给一只会被渲染侧当作配置不全而忽略（见 normalizeRenderFields）。
  final String eyeColorL;

  /// 右眼颜色（角色自身视角的右）；'none' 表示跟随 [eye]。
  final String eyeColorR;

  // ---- 头发 / 面罩 / 疤痕位置（头部差异化主力）----
  //
  // 为什么补这一组：实测 200 张成品头部两两平均差只有 32.8（真人 96.0），
  // 最像的一对只差 5.5。原因不是脸只有 8×8 画不下，而是**剪影没有被表达**：
  // 真人靠发型轮廓、面罩、疤痕位置在远处就能区分角色，我们全都没有字段。

  /// 发型：none（默认）/ short / spiky / bowl / long / slick。
  ///
  /// 发型是头部最大的剪影来源：它同时改正面发际线、顶面整块、后脑与两侧，
  /// 三个面一起变，3D 转动时才认得出来。默认 none 保证旧配方像素不变。
  final String hairStyle;

  /// 发色的直接 hex 值（`#RRGGBB`）。空字符串 = 未指定，回退到 palette.dark。
  ///
  /// 2026-12-13 起 [hairColor]（填调色板槽位名那条路）已删除：真实 API 连跑
  /// 三条全部只写 hairHex，200 条内置配方里零使用。槽位名那条路唯一的产物
  /// 是 `accent`/`dark` 这类撞色，不如让模型直接给色值。
  final String hairHex;

  /// 发长：0 = 发型表原样，1 = 两鬓与后脑都垂到下颌一线。
  ///
  /// 为什么要它：`hairStyle` 是「一种剪影」，同一发型画出来永远是同一个长度，
  /// 于是「短发/齐肩/披肩」这种最直观的个体差在词表里根本没有表达。
  /// 这里只拉长两鬓和后脑（正面发际线不动），默认 0 保证旧配方逐像素不变。
  final double hairLength;

  /// 发量：-1 = 贴头（额头露得多）/ 0 = 发型表原样 / 1 = 厚到压住眉毛。
  ///
  /// 改的是正面发际线高度（含逐列剪影），顶面与后脑不动——这是「同一种
  /// 发型但发量不同」的主要读法，比再堆一个发型名更能拉开区分度。
  final double hairVolume;

  /// 嘴宽档：-1 = 最窄（2px）/ 0 = 按角色名抽真人分布 / 1 = 最宽（6px）。
  ///
  /// 嘴宽本来就是按名字抽的（6px 57%、2px 13%、4px 9%…），但那是「运气」，
  /// 配方层没法按人物设定主动调。这个档位只做「在已抽到的宽度上加减」，
  /// 所以既保留分布，又让「抿嘴的刺客」和「大嘴的商人」能显式区分。
  final double mouthWidth;

  /// 眼距档：-1 = 内收（眼宽同时收到 1px）/ 0 = 标准 / 1 = 外扩。
  ///
  /// 8×8 的脸只放得下三档；默认 0 与原写死的 x9–10 / x13–14 完全一致。
  final double eyeGap;

  /// 面罩：none（默认）/ half（遮下半张脸）/ eyes（遮眼部一条）。
  final String maskStyle;

  /// 面罩颜色；'none' 时回退到 palette.dark。
  final String maskColor;

  /// 面罩色的直接 hex 值；非空时优先于 [maskColor]。
  final String maskHex;

  /// 疤痕位置：cheekL（默认，历史位置）/ cheekR / brow / cross。
  final String scarStyle;

  /// 眉毛形状：straight（默认，历史 2px 平眉）/ angry（内低外高）/ sad（内高外低）/ thick（2px 高）。
  /// 只改形状、不引入新颜色，所以对 colorLimit 零压力；只在 ramp 生效。
  final String browStyle;

  /// 鼻子形状：line（默认，1 行 2px）/ dot（1px 点）/ bridge（2px 竖影 + 高光）。
  final String noseStyle;

  /// 腮红形状：cheek（默认，两颊各 1px）/ band（跨双颊 2px 横带）。
  final String blushStyle;

  factory RecipeHead.fromJson(Map<String, dynamic>? d) {
    d ??= const {};
    String s(String k, String def) => d![k] is String && (d[k] as String).isNotEmpty
        ? d[k] as String
        : def;
    // 数值字段：模型偶尔给字符串（"0.4"），也接受；解析不出来就回默认。
    double n(String k, double def) {
      final v = d![k];
      if (v is num) return v.toDouble();
      final parsed = double.tryParse('${v ?? ''}');
      return parsed ?? def;
    }
    // 面罩色只在真有面罩时才有意义。实测模型会在 maskStyle="none" 时照样
    // 写一个 maskHex（老是顺手把脸色填进去），下游没有任何一处会读它，
    // 但它会一路写进配方 JSON 和诊断包。这里直接清空，像素完全不变。
    final maskStyle0 = s('maskStyle', 'none');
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
      faceAccent: s('faceAccent', 'none'),
      jawStyle: s('jawStyle', 'plain'),
      eyeShape: s('eyeShape', 'auto'),
      pupilStyle: s('pupilStyle', 'auto'),
      eyeColorL: s('eyeColorL', 'none'),
      eyeColorR: s('eyeColorR', 'none'),
      hairStyle: s('hairStyle', 'none'),
      hairHex: s('hairHex', ''),
      hairLength: n('hairLength', 0).clamp(0.0, 1.0),
      hairVolume: n('hairVolume', 0).clamp(-1.0, 1.0),
      mouthWidth: n('mouthWidth', 0).clamp(-1.0, 1.0),
      eyeGap: n('eyeGap', 0).clamp(-1.0, 1.0),
      maskStyle: maskStyle0,
      maskColor: s('maskColor', 'none'),
      maskHex: maskStyle0 == 'none' ? '' : s('maskHex', ''),
      scarStyle: s('scarStyle', 'cheekL'),
      browStyle: s('browStyle', 'straight'),
      noseStyle: s('noseStyle', 'line'),
      blushStyle: s('blushStyle', 'cheek'),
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
        'faceAccent': faceAccent,
        'jawStyle': jawStyle,
        'eyeShape': eyeShape,
        'pupilStyle': pupilStyle,
        'eyeColorL': eyeColorL,
        'eyeColorR': eyeColorR,
        'hairStyle': hairStyle,
        'hairHex': hairHex,
        'hairLength': hairLength,
        'hairVolume': hairVolume,
      'mouthWidth': mouthWidth,
      'eyeGap': eyeGap,
        'maskStyle': maskStyle,
        'maskColor': maskColor,
        'maskHex': maskHex,
        'scarStyle': scarStyle,
        'browStyle': browStyle,
        'noseStyle': noseStyle,
        'blushStyle': blushStyle,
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
    this.detail = 'none',
    this.detailColor = 'auto',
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

  /// 小件（微件）：none / buttons / zipper / pocket / stitch / patch / belt。
  ///
  /// 由来（100 张实测 + `Output/hue_families.py`）：色相族我们 2.5、真人 2.0，
  /// 明度档我们 10、真人 7，唯独精确色数 27 对 91。把色距闸门从 260 放开到
  /// 150 色数几乎不动，给像素加 1~2 级微扰能灌到 105 但肉眼完全看不出来——
  /// 说明差距不是「颜色的数量」，是**大面积纯色块缺结构小件**。真人一件衣服上
  /// 会有纽扣、口袋、缝线、拉链、补丁，每个都是独立的小色块，这才是那 91 个色
  /// 的主要来源，也是「一块布」和「一件衣服」的区别。
  final String detail;

  /// 小件颜色；'auto' 表示按主体明度自动选 light/dark（保证可见）。
  final String detailColor;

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
      detail: s('detail', 'none'),
      detailColor: s('detailColor', 'auto'),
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
        'detail': detail,
        'detailColor': detailColor,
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
    this.hat = 'auto',
    this.hatStyle = 'auto',
    this.hatTrim = 'none',
    this.jacket = 'auto',
    this.sleeves = 'auto',
    this.pants = 'auto',
    this.glasses = 'none',
    this.glassesStyle = 'round',
    this.cuffs = 'none',
    this.garmentStyle = 'auto',
    this.hemCut = 'none',
    this.trimOutline = true,
    this.rampSteps = 5,
    this.recess = 1.9,
    this.edgeLight = true,
    this.shoulder = 'none',
    this.sash = 'none',
    this.belt = 'none',
    this.buckle = 'none',
    this.collar = 'none',
    this.chestEmblem = 'none',
    this.cuffStyle = 'band',
    this.armStyle = 'auto',
    this.legStyle = 'auto',
  });

  /// 帽子/头发主色。
  ///
  /// - `auto`（默认）：按内层自动补一层头发 —— 只有「提示词里写了没有」才不画。
  /// - `none`：明确不戴帽子/光头。
  /// - 其他：调色板键或 `#RRGGBB`。
  ///
  /// **为什么默认值从 `none` 改成 `auto`**：配方由模型生成，模型在拿不准时
  /// 一律填 `none`，于是生成出来的皮肤是「一颗光方块 + 一层贴身色块」。外层
  /// 壳与内层之间本来有 0.5 格空隙，画满时能读出厚度；空着就完全没有轮廓起伏。
  /// 改成默认全开后，模型只需要描述「哪里没有」（无袖 / 短裤 / 光头），
  /// 不用再逐个部位点名「有」。
  final String hat;

  /// 造型：helmet（全覆盖）/ hair（顶部+后发+两侧刘海）/ cap（顶+帽檐）/
  /// hood（兜帽：顶部+后脑全铺，正面挖一个不规则的开口）
  final String hatStyle;

  /// 帽檐/发带/装饰色；'none' 无。
  final String hatTrim;

  /// 夹克（身体外层）色；语义同 [hat]（`auto` 默认 / `none` 不画）。
  final String jacket;

  /// 袖子（双臂外层）色；语义同 [hat]。
  final String sleeves;

  /// 裤腿（双腿外层）色；语义同 [hat]。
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
  /// - `auto`（默认）：有 `auto` 部位时按 `outline` 画，否则按 `full`。
  ///   自动补出来的外层与内层同色，若按 `full` 画会整块盖住内层的胸记 /
  ///   腰带 / 花纹，所以给 `auto` 部位默认走 `outline`。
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

  /// 外层凹凸强度（结构光照倍数）。
  ///
  /// 作用是让外层壳「凸出来」：把每个面按「上亮下暗 + 竖向褶皱」重着色的幅度
  /// 放大。1.5 左右时同一顶帽子上会同时出现近白高光和近黑阴影，边缘开始有
  /// 硬转折，读起来是「有厚度的实体」而不是「贴上去的色板」。
  ///
  /// **默认 1.9**：四组对照实测（`Output/_outer_variants.html`），1.9 配合
  /// [edgeLight] 是观感最好的一组 —— 头部邻差 +43%、躯干 +56%。
  /// 1.0 是历史行为（不放大），只在需要逐像素兼容老皮肤时才用。
  ///
  /// 代价：调太高（>2.0）会让窄面（4px 的袖子/裤腿）只剩两档色，褶皱反而
  /// 消失，整块料变成一条亮一条暗的竖条纹。
  final double recess;

  /// 是否给外层画一圈 1px 边缘反光（手绘皮肤常见的「描边 + 内高光」）。
  ///
  /// 做法：沿外层**实际轮廓**（不是 UV 矩形）的内侧补一道比本体亮一档的
  /// 1px 线，让布料边缘产生「翻起来」的受光。它和已有的深色描边
  /// （[trimOutline]）是一对：深色在外、亮色在内，厚度感才成立。
  ///
  /// **默认开**：这组对照里它才是质感主力（单独开就有头 +36% / 躯干 +52%），
  /// 远比单调 [recess] 有效。老配方若需精确复现可显式写 `edgeLight: false`。
  final bool edgeLight;

  /// —— 局部部件层（v11）——
  ///
  /// 旧版外层只有「一块壳 + 挖空 + 打光」，能认出角色的肩甲、斜挎带、腰扣、
  /// 翻领、胸徽全部缺席——它们此前只在内层 body/arms/legs 上，被外层一盖就
  /// 看不见。这组字段把辨识度提到外层之上，画在衣物壳之后、脸之前，
  /// 因此无论 [garmentStyle] 怎么挖，部件都在。全部默认 'none'，
  /// 老配方一个字段不写，外观完全不变。

  /// 肩甲 / 披肩色：给左右臂顶端各画一块肩部覆盖。色名 / 'none'。
  final String shoulder;

  /// 斜挎带色：从肩到对侧腰的一条斜带，穿过躯干正面。色名 / 'none'。
  final String sash;

  /// 腰带色：躯干腰部一圈。色名 / 'none'。
  final String belt;

  /// 腰扣色：腰带正中的一块亮色扣。色名 / 'none'；需 [belt] 同时有值。
  final String buckle;

  /// 翻领色：领口左右两片 V 形翻领。色名 / 'none'。
  final String collar;

  /// 胸徽色：胸口正中的小徽记（比 body.emblem 更靠上层）。色名 / 'none'。
  final String chestEmblem;

  /// 袖口样式：'band'（一圈实带，旧行为）/ 'frill'（褶边，交替亮暗）。
  final String cuffStyle;

  /// 手臂外层的造型，独立于躯干的 [garmentStyle]。
  /// 'auto' = 沿用旧规则（非 full 一律 sleeve）；可显式写 full/outline/open/sleeve。
  final String armStyle;

  /// 腿外层的造型，语义同 [armStyle]。
  final String legStyle;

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
      hat: s('hat', 'auto'),
      hatStyle: s('hatStyle', 'auto'),
      hatTrim: s('hatTrim', 'none'),
      jacket: s('jacket', 'auto'),
      sleeves: s('sleeves', 'auto'),
      pants: s('pants', 'auto'),
      glasses: s('glasses', 'none'),
      glassesStyle: s('glassesStyle', 'round'),
      cuffs: s('cuffs', 'none'),
      garmentStyle: s('garmentStyle', 'auto'),
      hemCut: s('hemCut', 'none'),
      trimOutline: b('trimOutline', true),
      rampSteps: i('rampSteps', 5, 1, 6),
      recess: () {
        final v = d!['recess'];
        if (v is num) return v.toDouble().clamp(0.5, 3.0);
        return 1.9;
      }(),
      edgeLight: b('edgeLight', true),
      shoulder: s('shoulder', 'none'),
      sash: s('sash', 'none'),
      belt: s('belt', 'none'),
      buckle: s('buckle', 'none'),
      collar: s('collar', 'none'),
      chestEmblem: s('chestEmblem', 'none'),
      cuffStyle: s('cuffStyle', 'band'),
      armStyle: s('armStyle', 'auto'),
      legStyle: s('legStyle', 'auto'),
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
        'recess': recess,
        'edgeLight': edgeLight,
        'shoulder': shoulder,
        'sash': sash,
        'belt': belt,
        'buckle': buckle,
        'collar': collar,
        'chestEmblem': chestEmblem,
        'cuffStyle': cuffStyle,
        'armStyle': armStyle,
        'legStyle': legStyle,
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

/// 配方的默认角色名。渲染层用它判断「这条配方有没有真实角色身份」——
/// 内置皮肤、测试用例都带名字，只有最小配方与单元测试会落到这个默认值。
const String kDefaultSkinName = '角色皮肤';

/// 去掉「同族变体」后缀后的名字，用于一切**该由造型决定、不该由变体序号决定**
/// 的哈希选择（外层覆盖率配额等）。
///
/// 同族变体（`红骑士·A` / `·B` / `·C`）是同一套造型的换色，必须共享同一份
/// 外层策略；否则会出现 A 有外套、B 光着膀子——那就不是同族了。所以凡是用
/// 名字做种子的地方都要先过这个函数。
String skinNameSeed(String name) =>
    name.replaceFirst(RegExp(r'·[A-Z]+$'), '');

/// 一份完整皮肤配方。
class SkinRecipe {
  const SkinRecipe({
    this.name = kDefaultSkinName,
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
    this.toneK = 1.0,
    this.highlightBoost = 0.0,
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
  /// - `ramp`：每个材质派生明暗色阶，按面的朝向导光，并叠加噪声与描边。
  ///
  /// 实测对比：flat 生成的皮肤只有 8–12 种颜色，真实手绘皮肤有 124–672 种，
  /// 这是「层次不够分明」的根因。ramp 模式就是补这块差距。
  ///
  /// **默认值保持 flat（2026-12-10 明确）**：146 个生产配方的 `shading` 全部
  /// 显式写了 `ramp`，所以这个字段已不再表达决策，遂从配方提示词里移除。
  /// 但生成路径不会因此失去 ramp——`normalizeRenderFields()` 会统一注入。
  /// 之所以不把默认值改成 ramp：`const SkinRecipe()` 的语义是 flat，大量
  /// 最小配方与测试以它为基准，改默认值会在渲染层引发大面积静默变化。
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

  /// 主体明暗配额系数（**参与** JSON 序列化，非默认值才写）。
  ///
  /// 1.0 = 原色；<1 整体压深；>1 整体提亮。**只在取色出口生效**，不改造型、
  /// 不改配色分区，所以图案/徽记/接缝全都不受影响。
  ///
  /// 为什么挂在 [color] 而不是改写 palette：实测大量配方把颜色**直接写成
  /// hex**（`body.base: "#C8CCD4"`）而不走 palette 键，只改 palette 会出现
  /// 「袖口压深了、躯干还是亮」的黑手套。挂在取色口才能保证所有部件同步。
  ///
  /// 早期它被当作「纯渲染期参数」不序列化，代价是配方存盘再读回来明暗配额
  /// 消失：`normalizeRenderFields` 本身就是 `toJson → 改 json → fromJson`，
  /// 于是「编辑器里看到的样子」与「导出的配方再渲一遍」不一致。现在写盘。
  final double toneK;

  /// 高光件提亮比例（**参与** JSON 序列化，非默认值才写）。
  ///
  /// 深色系角色无法靠「整体乘系数」提亮——底色本来就是 0.1 量级，乘上去
  /// 仍是暗的，硬提只会把整件衣服洗成灰。真人皮肤那 16% 的亮，靠的是
  /// 金属边、眼睛、发光件、围裙这些**小面积件**，不是大面积布面。
  ///
  /// 所以这里只对「明显比主体底色亮的色」朝白插值，主体不动。判断依据是
  /// 该色亮度 > base 亮度 + 0.12，不认键名——模型自起的色名（steel/gold/
  /// leather）键名不统一，按亮度筛才稳。
  final double highlightBoost;

  /// 取色名对应的 Color；'none' 或未知返回 null（表示不画该零件）。
  Color? color(String name) {
    if (name == 'none' || name.isEmpty) return null;
    final hex = palette[name];
    var c = parseRecipeColor(hex ?? name);
    if (toneK != 1.0) c = scaleRecipeColor(c, toneK);
    if (highlightBoost > 0) {
      final baseHex = palette['base'];
      final baseC = baseHex == null ? null : parseRecipeColor(baseHex);
      if (baseC != null && lumOfColor(c) > lumOfColor(baseC) + 0.12) {
        c = liftRecipeColor(c, highlightBoost);
      }
    }
    return c;
  }

  /// 忽略 [toneK] 的取色。肤色、眼睛这类「不该跟着衣服走」的部件用它。
  Color? rawColor(String name) {
    if (name == 'none' || name.isEmpty) return null;
    final hex = palette[name];
    return parseRecipeColor(hex ?? name);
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
      toneK: _parseTone(json['toneK'], 1.0),
      highlightBoost: _parseTone(json['highlightBoost'], 0.0),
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
        // 非默认才写：1.0 / 0.0 是绝大多数配方，写出来只会让配方库与
        // 快照测试的 diff 变噪。
        if (toneK != 1.0) 'toneK': toneK,
        if (highlightBoost != 0.0) 'highlightBoost': highlightBoost,
      };
}

/// 解析渲染系数（[SkinRecipe.toneK] / `highlightBoost`）：缺失走默认，
/// 非数或越界一律夹回安全区间。
///
/// 夹区间是为了防止手改配方或旧实验数据把整张皮肤乘成纯黑（K=0）或全白。
/// 上限 3.0 对 8 位通道来说已经足够，再高只会溢出后又被截断。
double _parseTone(Object? v, double fallback) {
  final d = v is num ? v.toDouble() : double.tryParse('${v ?? ''}');
  if (d == null || d.isNaN || d.isInfinite) return fallback;
  return d.clamp(0.2, 3.0).toDouble();
}

/// 解析着色模式：只接受 ramp，其余（含缺失）一律走 flat 以兼容旧配方。
///
/// 注意：**不要**把它改成「缺失=ramp」。`const SkinRecipe()` 的默认语义是 flat，
/// 大量测试与最小配方依赖这个基准；改默认值会在渲染层引发大面积断言变化。
/// 「生成路径必须走 ramp」这件事由 `normalizeRenderFields()` 显式注入，不靠默认值。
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
///
/// **注意这里是安全网，不是策略层**：提示词与扩写槽统一建议 **12–24**
/// （2026-12-10 对齐，实测 208 个配方取值都在 12–22）。解析层故意保留
/// 更宽松的 4–24，因为它是兜底——旧配方或手写配方写 4 时不该被静默改写，
/// 而要引导模型往 12–24 走，那是提示词的职责。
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
  final map = Map<String, dynamic>.from(decoded);

  // 实测：模型偶尔把顶层 colorLimit 误塞进 outer 对象里。
  // 解析器只读顶层，限色就静默失效（色数从 30 多膨胀到 300 多，质感变磨砂塑料）。
  // 必须在 fromJson 之前提上来——一旦 fromJson 跑完，这个信息就丢了。
  final misplacedOuter = map['outer'];
  if (misplacedOuter is Map && misplacedOuter.containsKey('colorLimit')) {
    final v = misplacedOuter.remove('colorLimit');
    final top = map['colorLimit'];
    if (top == null || top == 0 || top == '0') map['colorLimit'] = v;
  }
  return SkinRecipe.fromJson(map);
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
