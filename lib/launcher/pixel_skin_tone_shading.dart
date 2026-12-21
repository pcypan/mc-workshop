part of 'pixel_skin_painter.dart';

/// 按配方绘制一张 64×64 皮肤 PNG。
///
/// 绘制分两条路径：
/// - **色阶路径**（配方 `shading: "ramp"` 时启用）：每个材质自动派生 5 阶明暗，
///   按面的朝向导光明度，叠加微噪声与描边，接近手绘像素画的层次；
/// - **旧路径**（默认）：沿用单色平涂，保证历史配方像素输出完全不变。
///
/// 两条路径共用 UV 布局与零件逻辑，只换「怎么填一块面」这一个环节。
/// 主体明暗配额：把一部分角色整体推到深色档，另一部分推到亮色档。
///
/// 依据是分段亮度统计（真人 203 张 / 我们 248 张）——缺口不在过渡，在两端：
///
/// | 区域 | 极黑 <0.10 | | 极亮 >0.90 | |
/// |---|---|---|---|---|
/// | | 真人 | 我们 | 真人 | 我们 |
/// | 外层躯干 | 45.3% | 12.5% | 8.9% | 0.6% |
/// | 外层四肢 | 53.2% | 3.4% | 6.5% | 0.5% |
/// | 腿 | 23.6% | 7.2% | 10.1% | 0.5% |
///
/// 而单图跨度 p95−p5 只差 12（真人 180 / 我们 168），说明**不是层次不够，
/// 是主体色本身不够极端**：真人大量角色穿黑裤深外套，我们全身集中在中灰。
/// 这一条在配色层解决，绘制层（色阶/渐变/描边/缝线）碰不到它——前五条
/// 绘制层尝试全部零收益，原因就在这里。
///
/// 只给副本挂一个 [SkinRecipe.toneK]，由 `SkinRecipe.color` 在取色出口统一
/// 乘。**不改 palette 里的 hex**：第一版改了 palette，结果只压到走 palette
/// 的部件，直接写 hex 的躯干底色没变，3D 里出现「黑手套配亮躯干」。
SkinRecipe _toneRecipe(SkinRecipe r) {
  if (r.name == kDefaultSkinName) return r;
  // 独立盐：与 #innerDetail / #cover 不相关，三类配额才不会绑在同一批角色上。
  var hash = 0x811C9DC5;
  for (final cu in '${r.name}#tone'.codeUnits) {
    hash ^= cu;
    hash = (hash * 0x01000193) & 0x7FFFFFFF;
  }
  final h = hash % 100;
  final double k;
  double boost = 0;
  if (h < 28) {
    // 原为 0.33。实测（tools/tone_sweep.dart 五档扫描，钢铁侠正红 #B3201E）：
    // 0.33 渲染后躯干是 #3B2B0B 的褐色，红金完全消失；≥0.5 色相才回来。
    // 跨度指标上 0.33 反而最高（241 vs 1.0 档的 146），因为它是把角色劈成
    // 「极深衣服 + 全白配件」去硬刷明暗差——拿色相换指标，观感崩。
    // 0.62：保留「这一档整体偏深」的意图（mean 约 89，1.0 档是 115），
    // 但不再把品牌色洗成泥。
    k = 0.62;
  } else if (h < 44) {
    // 亮端分两类。依据是 10 张概念图的取值分布：模型画面的亮几乎全落在
    // 金属边/眼睛/发光件上（占比 1–5%），整件衣服浅的只有 baker 那类角色。
    // 一个系数管不住两种人——浅色系乘 1.45 是「衣服更亮」，深色系乘多少
    // 都还是暗的，只能把高光件单独顶上去。
    final baseC = r.rawColor('base');
    final baseLum = baseC == null ? 0.5 : _lumOf(baseC);
    if (baseLum >= 0.60) {
      k = 1.65; // 浅色系：整体提亮（原 1.65，略降避免白布过曝失去档位）
    } else {
      k = 1.0; // 深色系：主体不动
      boost = 0.75; // 只把亮件朝白推
    }
  } else {
    return r;
  }
  return SkinRecipe(
    name: r.name,
    palette: r.palette,
    head: r.head,
    body: r.body,
    arms: r.arms,
    legs: r.legs,
    outer: r.outer,
    cape: r.cape,
    shading: r.shading,
    noise: r.noise,
    colorLimit: r.colorLimit,
    toneK: k,
    highlightBoost: boost,
  );
}

Future<Uint8List> paintPixelSkin(SkinRecipe r,
    {double bakeStrength = kSkinBakeStrength,
    double bakeAo = kSkinBakeAo,
    int bakeMinFaceWidth = kSkinBakeMinFaceWidth,
    int limbRampCap = kSkinLimbRampCap,
    String outerDrop = '',
    bool lockTone = false,
    bool lockOuter = false}) async {
  // 主体明暗配额：一份被推深/推亮的配色副本，后续所有部件都读它。
  // 只换配色，不动造型与结构，所以和露肤/细节配额互不干扰。
  //
  // [lockTone] 为 true 时跳过这一步：配色已由图像模型采样锁定（品牌色是
  // 「事实」不是「风格」），再按角色名 hash 乘 0.33 会把正红洗成棕 ——
  // 实测钢铁侠 #B3201E 渲染后躯干是 #3B2B0B，整张看不出红金。
  final t = lockTone ? r : _toneRecipe(r);
  final b = PixelBuffer();
  final base = t.color(t.head.base) ?? const ui.Color(0xFFC8CCD4);
  final dark = t.color('dark') ?? const ui.Color(0xFF969CA6);
  final light = t.color('light') ?? const ui.Color(0xFFE4E7EC);
  final trim = t.color('trim') ?? const ui.Color(0xFF141418);

  // 头 / 躯干 / 四肢必须有各自的底色：head.base 通常是肤色，body.base 才是衣服色。
  // 曾经把 head.base 当全图兜底色传给四个绘制函数，导致配方里的 body/arms/legs
  // .base 完全失效——角色无论穿什么都是肤色底，看起来像没穿衣服。
  // 旧配方没写这三个字段时仍回落到 head.base，像素输出与旧版一致。
  final bodyBase = t.color(t.body.base) ?? base;
  final armsBase = t.color(t.arms.base) ?? base;
  final legsBase = t.color(t.legs.base) ?? base;

  final rampMode = t.shading == 'ramp';

  // 头部底色用**原配方**的肤色：明暗配额只管衣服，不把人脸一起压深/提亮。
  final skinBase = r.color(r.head.base) ?? base;

  _drawHead(b, t, skinBase, dark, light, trim);
  _snap('01_head', b);
  _drawBody(b, t, bodyBase, dark, light);
  _snap('02_body', b);
  _drawArms(b, t, armsBase, dark, light);
  _snap('03_arms', b);
  _drawLegs(b, t, legsBase, dark, light);
  _snap('04_legs', b);
  _drawOuter(b, t,
      limbRampCap: limbRampCap, outerDrop: outerDrop, lockOuter: lockOuter);
  _snap('05_outer', b);

  // —— 面内柔边 ——
  //
  // 把躯干/四肢的内层各面做一次 1:2:1 的纵向混合。原因：手绘皮肤的色带交界
  // 是「一行过渡色」，我们每段都是 b.fill 硬边——放大看就是一条条色带拼贴，
  // 整面读不出连续的明暗流动（真人面内相邻步进 0.026~0.081，我们 0.04~0.10，
  // 且全部集中在段边界上）。混合量压在 0.34，只吃掉段边界那一档，不糊图案。
  // 不作用于头：脸上 1 像素就是五官，糊一下就没了。
  if (rampMode) {
    const regions = <List<int>>[
      [20, 20, 8, 12], [32, 20, 8, 12], [16, 20, 4, 12], [28, 20, 4, 12],
      [44, 20, 4, 12], [36, 52, 4, 12], [4, 20, 4, 12], [20, 52, 4, 12],
      [44, 32, 4, 12], [36, 48, 4, 12], [4, 32, 4, 12], [20, 48, 4, 12],
    ];
    for (final g in regions) {
      _softenVertical(b, g[0], g[1], g[2], g[3], 0.34);
    }
    // —— 面内纵向明暗坡 ——
    //
    // 柔边只吃掉段边界，不会给一块平色长出层次。逐格比亮度发现真人同一块
    // 面料从上到下每行差 0.04~0.15（右臂 y20 0.57 → y23 0.82），而我们是
    // 四行同一个 0.25。这里给每面叠一条 0.93→1.07 的线性坡：整面读起来是
    // 「一块布有光」，而不是「一块色板」。
    //
    // 幅度压在 ±7%：再大就会把袖色推成渐变贴图，丢手绘的平涂质感。
    for (final g in regions) {
      _rampVertical(b, g[0], g[1], g[2], g[3]);
    }
    _snap('05c_ramp', b);
    // 细颗粒微差试过一版（每格 ±3% 亮度抖动，期望把面内唯一色从 12 抬到 17）：
    // 实测色数一位没变——全局限色的色距闸门把这些微差合并回了同一档。
    // 要靠它加色数，得同时放开限色，而那会让整图回到「几百色的噪声图」，
    // 所以这条没有保留，只留柔边。
    _snap('05b_soften', b);
  }

  // 色阶模式下，在零件都画完之后统一加一层细节（噪声 + 材质交界描边）。
  // 放在最后是因为它要读回已画好的像素：纹样、徽记、眼睛这些细节
  // 不该被噪声打散，也不该被描边盖住。
  if (rampMode) {
    _finishRampDetail(b, t,
        bakeStrength: bakeStrength,
        bakeAo: bakeAo,
        bakeMinFaceWidth: bakeMinFaceWidth,
        lockOuter: lockOuter);
    _snap('06_detail', b);
  }

  return b.toPng();
}

/// 面内纵向柔边：把 [y]..[y+h] 每一行朝「上下两行均值」混一部分。
///
/// 只混不透明像素；alpha 不一致（镂空、半透明）时不动，避免把边缘混出脏边。
/// [amount] 0 不混、1 完全均化；0.34 大约只吃掉段边界那一档。
void _softenVertical(PixelBuffer b, int x, int y, int w, int h, double amount) {
  if (h < 3 || amount <= 0) return;
  final src = <ui.Color?>[];
  for (var j = 0; j < h; j++) {
    for (var i = 0; i < w; i++) {
      src.add(b.get(x + i, y + j));
    }
  }
  ui.Color? at(int j, int i) => src[j * w + i];
  for (var j = 1; j < h - 1; j++) {
    for (var i = 0; i < w; i++) {
      final c = at(j, i);
      final up = at(j - 1, i);
      final dn = at(j + 1, i);
      if (c == null || up == null || dn == null) continue;
      if (c.a < 1 || up.a < 1 || dn.a < 1) continue;
      final mid = ui.Color.lerp(up, dn, 0.5)!;
      b.set(x + i, y + j, ui.Color.lerp(c, mid, amount)!);
    }
  }
}

/// 头顶发束：8 列各给一档明度，正中一条发缝高光，底部两行发际阴影。
///
/// 依据是头顶面（内层 8,0 的 8×8）逐格统计：真人 10.1 色，我们此前是
/// **一整块发色**（5.7 色）——俯视看就是一块色板。手绘皮肤在这一面上画
/// 发流：列与列之间有 0.03~0.08 的明度差，正中常有一条受光（发缝），
/// 靠近发际的两行压暗表示投影。加完这一层，那一面才有「头发」的读法。
void _hairTopStrands(PixelBuffer b, int x, int y, int w, int h, ui.Color c,
    {int seed = 0}) {
  // 逐格伪随机（不是逐列）：真人头顶大多是一格格深浅不一的斑块，第一版
  // 试过「每列一个定值」，放大看是整齐的竖栅栏（真人有斑块，没有栅栏）。
  for (var j = 0; j < h - 2; j++) {
    for (var i = 0; i < w; i++) {
      final n = ((seed ~/ 7 + i * 29 + j * 47) & 0x7) / 56.0; // 0 .. 0.125
      final k = (0.96 + n).clamp(0.88, 1.12);
      b.set(x + i, y + j, PixelBuffer.scale(c, k));
    }
  }
  final seam = PixelBuffer.scale(PixelBuffer.lighten(c, 0.16), 1.02);
  for (var j = 1; j < h - 2; j++) {
    b.set(x + (w ~/ 2), y + j, seam);
  }
  b.fill(x, y + h - 2, w, 2, PixelBuffer.darken(c, 0.82));
}

/// 面内纵向明暗坡：每行叠一个线性亮度系数（顶 [topK]，底 [botK]）。
///
/// 为什么单独做一条：[`_softenVertical`] 只做 1:2:1 邻行混合，作用是把
/// 「段边界」吃掉，它不会**新增**任何明暗层次。把一张自研皮肤和一张真人
/// 皮肤的内层右臂 4×12 逐格打亮度就看得很清楚：
///
/// | 行 | 我们 | 真人 |
/// |---|---|---|
/// | y20–y23 | 0.25 0.25 0.25 0.29（四行一模一样） | 0.57 0.61 0.66 0.82 |
/// | y24–y26 | 0.23 0.24 0.25 | 0.38 0.47 0.43 |
/// | y30–y31 | 0.24 0.40 | 0.37 0.58 |
///
/// 真人在同一块面料里越往下越亮（或越暗），每行差 0.04–0.15，这就是「整面
/// 有颜色过渡」的实物形态；我们整块是同一个值，只在少数细节处突然跳到
/// 0.05 或 0.70——所以远景看是「一块平色＋几个黑点」，而不是「一块有光的布」。
void _rampVertical(PixelBuffer b, int x, int y, int w, int h,
    {double topK = 0.88, double botK = 1.12}) {
  if (h < 2) return;
  for (var j = 0; j < h; j++) {
    final k = topK + (botK - topK) * (j / (h - 1));
    for (var i = 0; i < w; i++) {
      final c = b.get(x + i, y + j);
      if (c == null || c.a < 1) continue;
      b.set(x + i, y + j, PixelBuffer.scale(c, k));
    }
  }
}

/// 一个材质的多阶明暗色阶。
/// 为什么需要这个：实测对比发现，我们生成的皮肤只有 8–12 种颜色，而真实
/// 手绘皮肤有 124–672 种。根因不是配色差，而是绘制时每个部位只用一个纯色
/// 填充（`b.fill(x, y, w, h, base)`），一个材质只有 1 阶色调。
///
/// 手绘像素画家的做法是给每个材质准备 3–5 阶同色系色调：
/// 暗部 → 中暗 → 主色 → 亮部 → 高光，再用「面的朝向」和「离光源远近」挑阶。
/// 这样同一块布料在正面、侧面、顶部会呈现不同明度，体积感就出来了。
///
/// 色阶由主色自动派生，不需要模型输出 5 个色值——模型给一个 #RRGGBB，
/// 我们按固定比例生成整条 ramp，既可控又不会让模型写出不协调的颜色。
class ShadeRamp {
  /// 从主色派生 [steps] 阶色阶，从最暗到最亮。
  ///
  /// 系数含义：<=1 是「乘算压暗」（0.42 表示该通道乘 0.42），>1 是「向白色靠近
  /// 的比例」（1.80 表示朝白色走 80%）。
  ///
  /// **旧值是 0.62 / 0.78 / 1.00 / 1.16 / 1.32，跨度太窄。** 问题出在上端：
  /// `lighten(c, 0.32)` 只是朝白色走 32%，主色明度 0.55 只能到 0.69 ——
  /// 永远出不了近白高光；下端同理，最暗只到 0.34，出不了近黑描边。
  /// 实测后果是躯干正面明度跨度只有 0.24，而 Namemc 手绘皮肤中位数是 0.64。
  /// 手绘脸的色阶经常是 0.04 / 0.15 / 0.27 / 0.58 / 0.86 这种「大步跳」，
  /// 不是均匀铺开。
  ///
  /// 现在取 0.46..1.62：实测 30 条内置皮肤的躯干跨度中位数落在 0.75 上下，
  /// 与手绘的 0.64 同一档，既拉开了明暗又不会每张都糊成「从纯黑到纯白」。
  /// （先试过 0.42..1.80，跨度中位数冲到 0.87、最亮撞到 1.00 被裁白，
  /// 整组皮肤对比度全偏高、失去个体差异，所以收回一档。）
  ShadeRamp(ui.Color base,
      {List<double>? levels, bool multiplyUp = false})
      : levels = levels ??
            const [0.40, 0.52, 0.66, 0.82, 1.00, 1.14, 1.28, 1.43, 1.58] {
    // 极限色（纯白 / 纯黑）没法双向伸展：纯白再 lighten 还是白（255 是上限），
    // 纯黑再 darken 还是黑，色阶会整体塌成一色。实测 cherry-schoolgirl 的
    // 上衣是 #FFFFFF，整块身体正面因此只剩一种颜色，体检判「几乎纯色」。
    //
    // 处理办法：按主色明度判断可扩展空间，不够就把色阶整体平移——
    // 亮色只往下压、暗色只往上提，保证 5 阶之间仍有可辨差值。
    final lum = _lumOf(base);
    final scale = _expandableScale(lum);
    final lo = this.levels.first;
    final hi = this.levels.last;
    for (final lv0 in this.levels) {
      final lv = _remapLevel(lv0, scale, lum, lo, hi);
      if (lv <= 1.0) {
        _steps.add(_shiftShadeHue(PixelBuffer.darken(base, lv), lv));
      } else if (multiplyUp) {
        // 乘法提亮：保持色相，只把亮度按比例推上去。
        // 深色皮革 / 深棕头发必须走这条：朝白混 34% 就能把 #2E1B0C 洗成
        // #75685F 的灰，帽顶和肩膀直接变成一块灰板。
        _steps.add(_shiftShadeHue(PixelBuffer.scale(base, lv), lv));
      } else {
        _steps.add(
            _shiftShadeHue(PixelBuffer.lighten(base, (lv - 1.0) / 1.0), lv));
      }
    }
  }

  /// 返回色阶可用的「偏移方向」：
  /// +1 表示只能往上提亮（主色很暗）、-1 表示只能往下压暗（主色很亮）、
  /// 0 表示双向都够用。
  static int _expandableScale(double lum) {
    // 往上提亮需要至少 0.25 的余量，往下压暗同理。
    final up = 1.0 - lum;
    final down = lum;
    if (up < 0.12) return -1;
    if (down < 0.12) return 1;
    return 0;
  }

  /// 把原始系数 [lv] 在受限方向上重新铺开。
  ///
  /// [lo] / [hi] 是色阶原始区间的两端，不再写死——上一版把 0.62/0.70 硬编码
  /// 在函数里，后来把默认色阶拉宽到 0.42..1.80 时这里会算错，t 直接被夹死。
  ///
  /// - 只能往下压（主色很亮）：铺到 0.30..1.00，暗部更狠，仍保留 5 阶差；
  /// - 只能往上提（主色很暗）：铺到 1.00..2.20，专门给深色角色留出高光余量。
  static double _remapLevel(double lv, int scale, double lum, double lo, double hi) {
    if (scale == 0) return lv;
    final span = hi - lo;
    final t = span == 0 ? 0.5 : ((lv - lo) / span).clamp(0.0, 1.0);
    if (scale < 0) return 0.12 + t * 0.88;
    return 1.00 + t * 1.60;
  }

  /// 各阶明度系数，从最暗到最亮。
  final List<double> levels;
  final List<ui.Color> _steps = [];

  /// 阶数。
  int get length => _steps.length;

  /// 取第 [i] 阶（自动夹在合法范围内）。
  ui.Color step(int i) => _steps[i.clamp(0, _steps.length - 1)];

  /// 最暗阶。
  ui.Color get darkest => step(0);

  /// 最亮阶。
  ui.Color get brightest => step(length - 1);

  /// 次亮阶（最亮阶往下退一档）。
  ///
  /// 专门给「边缘反光」用：反光要的是**比本体亮一档**，而不是亮到顶。
  /// 用 `brightest` 时，本来就很亮的外层料（毛皮、白钢甲）会被推到纯白，
  /// 描边效果变成一条死白的硬边，反而更廉价。
  ui.Color get penultimate => length <= 1 ? step(0) : step(length - 2);

  /// 主色（中间阶）。
  ui.Color get base => step(length ~/ 2);

  /// 按「面朝向」挑阶：给 [facingLight]（0=最暗、1=最亮）映射到色阶下标。
  ///
  /// 六面朝向的默认光照（近似 Minecraft 实际渲染）：
  /// 顶面 1.00（朝上最亮）· 正/背 0.72 · 左右侧 0.52 · 底面 0.25（最暗）。
  ///
  /// 映射刻意「拉伸」：把 0..1 用 1.15 倍放大后再夹住，让常用区间
  /// （正面 0.72 / 侧面 0.52）能覆盖到色阶两端的更亮/更暗阶，
  /// 否则中间阶永远用不到两端，看起来仍是「少几档」的平。
  ui.Color forLight(double facingLight) {
    final t = (facingLight * 1.15).clamp(0.0, 1.0);
    return step((t * (length - 1)).round());
  }

  /// 同 [forLight]，但在相邻两阶之间做线性混合、不量化到档。
  ///
  /// 为什么需要它：`forLight` 把连续的朝向光 `round()` 成整数档，同一个面上
  /// 的 8 列共用一组几乎相同的 facingLight，全部落进同一档 —— 一面就是一块
  /// 纯色。实测把外层档数从 5 加到 9，Sobel 梯度中位只从 0.0897 变到 0.0897，
  /// 因为变的是「整面落在第几档」，不是「面内有过渡」。
  ///
  /// 这个版本让相邻列落在两阶之间，横向才有真正的渐变。
  ui.Color atLight(double facingLight) {
    if (_steps.isEmpty) return const ui.Color(0xFF000000);
    if (_steps.length == 1) return _steps.first;
    final t = (facingLight * 1.15).clamp(0.0, 1.0);
    final pos = t * (_steps.length - 1);
    final i0 = pos.floor().clamp(0, _steps.length - 1);
    final i1 = (i0 + 1).clamp(0, _steps.length - 1);
    final f = pos - i0;
    if (f <= 0 || i0 == i1) return _steps[i0];
    return ui.Color.lerp(_steps[i0], _steps[i1], f)!;
  }
}

/// 色阶的色相偏移：暗部推向冷端、亮部推向暖端。
///
/// 原来派生色阶只有两种运算——压暗乘系数、提亮朝白色混，所以阴影是
/// 「主色加黑」、高光是「主色加白」，颜色本身没变。手绘像素皮肤不是这么画的：
/// 阴影会同时把色相推向冷端（蓝紫），高光推向暖端（暖黄），这样同一条色阶
/// 读起来是「一个物体在光下的不同位置」，而不是「同一桶漆调了明度」。
///
/// 关键约束：**只动色相与饱和度，不动明度**。明度跨度是审查阈值
/// （kMinLadderStep / kMinLadderSpread）与语料统计的基准，一旦偏移改了亮度，
/// 那套用 586 张皮肤校准出来的阈值就全部错位。
///
/// 幅度按「离主色多远」线性放大：最暗阶吃满 16°，最亮阶 9°，中间档很小。
/// 这样最暗色块（描边、阴影深处）最冷，高光最暖，中间调几乎不动。
const double kSkinShadowHueShift = 26.0;
const double kSkinHighlightHueShift = 14.0;
const double kSkinShadowSatGain = 0.10;
const double kSkinHighlightSatDrop = 0.05;

/// 冷端 / 暖端的锚点色相（度）：阴影朝 250°（蓝紫）靠，高光朝 55°（暖黄）靠。
const double _kCoolHue = 250.0;
const double _kWarmHue = 55.0;

/// 按色阶系数 [lv]（<1 压暗、>1 提亮）给颜色做一次色相偏移。
///
/// 低饱和色（灰、近白、近黑）偏移后几乎不变——色相在灰色上没有定义，
/// 这是刻意的：白钢甲、纯黑皮革不该突然泛紫。
ui.Color _shiftShadeHue(ui.Color c, double lv) {
  if (lv == 1.0) return c;
  if (lv < 1.0) {
    final t = ((1.0 - lv) / 0.60).clamp(0.0, 1.0);
    return _hueShiftToward(c, _kCoolHue, kSkinShadowHueShift * t,
        satDelta: kSkinShadowSatGain * t);
  }
  final t = ((lv - 1.0) / 0.58).clamp(0.0, 1.0);
  return _hueShiftToward(c, _kWarmHue, kSkinHighlightHueShift * t,
      satDelta: -kSkinHighlightSatDrop * t);
}

/// 把 [c] 的色相朝 [targetHue] 转，最多转 [maxDeg] 度；[satDelta] 是饱和度增量。
///
/// 走「最短弧」：从主色 20° 到 250° 是往回走 130°，从 350° 到 55° 是往前走 65°。
/// 不做最短弧就会出现一种颜色转 300° 转成另一个色系的情况。
ui.Color _hueShiftToward(ui.Color c,
    double targetHue, double maxDeg, {double satDelta = 0}) {
  final v = c.toARGB32();
  final a = (v >> 24) & 0xFF;
  final r = ((v >> 16) & 0xFF) / 255.0;
  final g = ((v >> 8) & 0xFF) / 255.0;
  final b = (v & 0xFF) / 255.0;

  final mx = r > g ? (r > b ? r : b) : (g > b ? g : b);
  final mn = r < g ? (r < b ? r : b) : (g < b ? g : b);
  final l = (mx + mn) / 2;
  final d = mx - mn;
  if (d < 0.004) return c; // 近乎无彩：色相无意义，原样返回

  final s0 = l > 0.5 ? d / (2 - mx - mn) : d / (mx + mn);
  double h;
  if (mx == r) {
    h = ((g - b) / d) % 6;
  } else if (mx == g) {
    h = (b - r) / d + 2;
  } else {
    h = (r - g) / d + 4;
  }
  h *= 60;
  if (h < 0) h += 360;

  var delta = (targetHue - h) % 360;
  if (delta > 180) delta -= 360;
  if (delta < -180) delta += 360;
  final step = delta.abs() < maxDeg ? delta : (delta.isNegative ? -maxDeg : maxDeg);

  final h1 = (h + step) % 360;
  final s1 = (s0 + satDelta).clamp(0.0, 1.0);
  return _hslToColor(h1 < 0 ? h1 + 360 : h1, s1, l, a);
}

/// HSL → RGB。色相回到 [0,360)，亮度沿用原值，所以明度不会被这步改动。
ui.Color _hslToColor(double h, double s, double l, int alpha) {
  double hue2rgb(double p, double q, double t) {
    var tt = t;
    if (tt < 0) tt += 1;
    if (tt > 1) tt -= 1;
    if (tt < 1 / 6) return p + (q - p) * 6 * tt;
    if (tt < 1 / 2) return q;
    if (tt < 2 / 3) return p + (q - p) * (2 / 3 - tt) * 6;
    return p;
  }

  final q = l < 0.5 ? l * (1 + s) : l + s - l * s;
  final p = 2 * l - q;
  final hn = h / 360.0;
  final r = hue2rgb(p, q, hn + 1 / 3);
  final g = hue2rgb(p, q, hn);
  final b = hue2rgb(p, q, hn - 1 / 3);
  int ch(double x) => (x * 255).round().clamp(0, 255);
  return ui.Color.fromARGB(alpha, ch(r), ch(g), ch(b));
}


/// 六面朝向的默认光照系数（0..1，越大越亮）。
///
/// 取自 Minecraft 实际渲染的观感：太阳在上方，顶面最亮；
/// 侧面受光最少所以压暗；底面几乎接不到光，最暗。
/// 这组系数决定了同一材质在不同面上的明度差，是「层次分明」的主要来源。
///
/// **左右侧不再共用 [side]。** 之前六面里「左」和「右」是同一个系数，
/// 等于光源正对着角色打过来——每个面各自明暗都对，合起来却没有方向感，
/// 整个人是「被环境光均匀糊亮」的。现在光源定在角色右前上（观者视角的左上方）：
/// 角色右侧的面走 [left]（受光），角色左侧的面走 [right]（背光），
/// 两侧差 0.15 刚好跨过大半档色阶——能读出来「光从哪来」，又不至于一边死黑。
///
/// 约定：在 UV 面的镜像对里，**x 较小的一侧是角色右侧**（头 (0,8)/(16,8)、
/// 躯干 (16,20)/(28,20)、左右臂四肢同理），调用点按这个约定挑 left/right。
class FaceLight {
  const FaceLight._();

  static const double top = 1.00;
  static const double front = 0.72;
  static const double back = 0.68;

  /// 侧面通档：分不清左右时的退路（披风侧片、外层袖侧等）。
  static const double side = 0.52;

  /// 受光侧（角色右侧）与背光侧（角色左侧）。
  static const double left = 0.60;
  static const double right = 0.45;
  static const double bottom = 0.25;
}

/// 在矩形区域填一个材质色阶，并按「面朝向 + 结构光照 + 横向渐变」自动挑阶。
///
/// 相比 `b.fill(..., base)` 的纯色平涂，这里做了三件事：
/// 1. 以 [FaceLight] 给整个面一个基础明度（侧面比正面暗，顶面最亮）；
/// 2. **垂直结构光照**：上沿受光提亮、下沿沉进环境阴影，让一个面内部
///    自然跨 3~4 档色阶。这是「看起来像一块材质」和「像一张彩纸」的分界，
///    详见 [sculpt]；
/// 3. 面内再做轻微横向渐变（左暗右亮，模拟圆柱侧面的受光衰减）。
///
/// [gradient] 为 true 时才做横向渐变；4 像素宽的手臂/腿面做渐变容易花，
/// 所以默认只在宽度 ≥ 6 的面开启。
/// 面内横向渐变（左暗右亮）的全局权重。1.0 = 原行为，0 = 整个面共用一档。
///
/// 实验用：实测同一行内相邻色的明度跳变率（h_step）自研 0.255、真人 0.141，
/// 高出近一倍。怀疑来源就是这个渐变——它让一张 8 列的脸横跨 1~2 个色阶档，
/// 档位交界处每列一步硬跳，于是每个面每行都长出「肉眼可见的竖条纹边」。
double kSkinGradScale = 1.0;

/// 垂直结构光照（顶亮底暗）的全局权重。1.0 = 原行为。
double kSkinSculptScale = 1.0;

/// 窄面（w ≤ 4，即四肢与所有侧/背面）行内压平强度。0 = 原行为，1 = 整行一色。
///
/// 依据：实测真人手臂正面的行内明度跳变率只有 0.03 —— 手绘皮肤在 4px 宽的面里
/// 一行就是**一个颜色**，横向不做渐变、不做抖动，体积感全靠行与行之间的明暗。
/// 我们同一位置是 0.11（3.7 倍），腿 0.08→0.11，躯干 0.23→0.34，全图因此多出
/// 一大截「行内碎边」。窄面本来也没有空间做横向渐变：4 列里摊 0.28 的光照差，
/// 每列都要跨档，等于每行都在制造 3 条硬边。
double kSkinNarrowFlat = 0.0;

void fillShaded(
  PixelBuffer b,
  int x,
  int y,
  int w,
  int h,
  ShadeRamp ramp,
  double facingLight, {
  bool gradient = false,
  double gradientAmount = 0.28,

  /// 垂直结构光照强度。0..1，实际用量会按高度自动衰减（见函数体）。
  ///
  /// 之所以要这个参数：旧版整个面共用 [facingLight] 一个值，面内只靠横向
  /// 渐变偏 ±0.14，跨不过一档色阶，于是任何正面都只剩相邻两档颜色来回。
  /// 实测躯干正面明度跨度 0.24，而 Namemc 手绘皮肤中位数 0.64 —— 手绘是
  /// 上沿打白、下沿压黑、接缝几乎纯黑，明暗跟「位置」强相关。
  ///
  /// 这里给的就是这种位置相关：顶行 +sculpt/2、底行 -sculpt/2。
  double sculpt = 0.40,
}) {
  // 矮面不做结构光照：h<=2 的条带（下摆、腰带）上下两行的差值会被放大成
  // 明显条纹，看起来像贴了两条不同色的胶带。按高度线性衰减到 0。
  final sculptGain = h <= 2 ? 0.0 : ((h - 2) / 6).clamp(0.0, 1.0) * sculpt * kSkinSculptScale;

  for (var row = 0; row < h; row++) {
    final ty = h > 1 ? row / (h - 1) : 0.5;
    // 窄面：先按「该行中列」算出一个代表色，整行刷同一个颜色。
    // 只在 w ≤ 4 的面生效（四肢 + 所有侧面），躯干/脸的 8px 面不受影响。
    final narrow = w <= 4 && kSkinNarrowFlat > 0;
    if (narrow) {
      var light = facingLight;
      if (sculptGain > 0) light += (0.5 - ty) * sculptGain;
      if (gradient && w > 1) {
        final t = ((w - 1) / 2.0) / (w - 1); // 中列
        light += (t - 0.5) * gradientAmount * kSkinGradScale;
      }
      final flat = ramp.atLight(light);
      for (var col = 0; col < w; col++) {
        b.set(x + col, y + row, flat);
      }
      continue;
    }
    for (var col = 0; col < w; col++) {
      // 基础明度：整个面共用。
      var light = facingLight;
      if (sculptGain > 0) {
        // 顶行 +sculptGain/2，底行 -sculptGain/2。
        light += (0.5 - ty) * sculptGain;
      }
      if (gradient && w > 1) {
        // 横向渐变：左边缘压暗、右边缘略提亮，模拟圆柱侧面受光衰减。
        // t: 0（最左）→ 1（最右）。偏移幅度由 gradientAmount 控制。
        final t = col / (w - 1);
        // -0.5 (左) → +0.5 (右)，乘以幅度后叠加到基础明度上。
        light = light + (t - 0.5) * gradientAmount * kSkinGradScale;
      }
      b.set(x + col, y + row, ramp.atLight(light));
    }
  }
}

/// 只给「已经画上去的像素」重新上色，透明像素一个都不动。
///
/// 为什么不能用 [fillShaded] 直接刷外层：外层帽子的形状是先 `b.fill` 铺、
/// 再 `_clearRect` 挖出来的（兜帽的脸上开口、头盔的两个眼窗）。`fillShaded`
/// 会把整个矩形重新填满，挖好的洞全部被糊回去 —— 兜帽立刻变成「蒙住整张脸
/// 的头套」，头盔变成没有眼窗的铁桶。这正是旧版帽子「一块死板方块」的来源：
/// 正面为了保住形状干脆不参与着色，于是正面永远是 `b.fill` 的纯色。
///
/// **按色阶下标（[baseStep]）而不是按百分比明度**：帽子的每个面都是 8×8
/// 里的一小块，`forLight` 那种「百分比映射 + 1.15 倍拉伸」会把顶面和正面
/// 都推到最亮阶，浅色帽子还看不出问题，深色帽子（#2E1B0C 这类皮革）
/// 的最亮阶是「朝白色走 62%」的灰白，顶面直接变成一块白铁皮。
/// 用下标就完全可控：顶面 4 / 正面 3 / 侧背 2 / 底 1，深色浅色都不会跑偏。
///
/// [sculpt] / [strand] 的单位都是「色阶档数」而不是明度百分比。
void _resculptExisting(
  PixelBuffer b,
  int x,
  int y,
  int w,
  int h,
  ShadeRamp ramp,
  int baseStep, {
  double sculpt = 1.1,
  double strand = 0.0,
  double gradient = 0.0,
  ui.Color? keep,
}) {
  final gain = h <= 1 ? 0.0 : sculpt;
  final keepArgb = keep?.toARGB32();
  final last = ramp.length - 1;

  // 每列「已画区间」的上下界。结构光照要贴着**实际形状**走，而不是 UV 矩形：
  // 鸭舌帽正面只占上面 2 行，若按整面 8 行算，帽檐会拿到「面顶部最亮」的光照，
  // 整条帽檐亮成一片，厚度感全无。按列取实际范围后，帽檐下缘自然落到暗部。
  final top = List<int>.filled(w, -1);
  final bot = List<int>.filled(w, -1);
  for (var col = 0; col < w; col++) {
    for (var row = 0; row < h; row++) {
      final c = b.get(x + col, y + row);
      if (c == null) continue;
      if (((c.toARGB32() >> 24) & 0xFF) == 0) continue;
      if (top[col] < 0) top[col] = row;
      bot[col] = row;
    }
  }

  for (var row = 0; row < h; row++) {
    for (var col = 0; col < w; col++) {
      if (top[col] < 0) continue; // 整列没画
      final px = b.get(x + col, y + row);
      if (px == null) continue;
      final argb = px.toARGB32();
      if ((argb >> 24) & 0xFF == 0) continue; // 没画的地方保持透明
      // 帽檐/发带这类已经指定颜色的细节不能被主色覆盖（否则帽檐线会消失）。
      if (keepArgb != null && argb == keepArgb) continue;

      final span = bot[col] - top[col];
      final ty = span <= 0 ? 0.5 : (row - top[col]) / span;
      var off = (0.5 - ty) * gain;
      if (gradient != 0 && w > 1) {
        off += (col / (w - 1) - 0.5) * gradient;
      }
      if (strand != 0) {
        // 竖向褶皱：每 3 列压一档，8 列宽的面正好落 2~3 道褶皱。
        //
        // 一开始写的是 1px 明暗交替，渲染出来是一层灰噪点（像电视雪花），
        // 读不出「布」。像素皮肤里能读出褶皱的最小周期是 3 列 —— 亮、平、
        // 暗三列一组，人眼才把它归成「起伏」而不是「脏」。
        if (col % 3 == 0) off -= strand;
      }
      final idx = (baseStep + off).round().clamp(0, last);
      b.set(x + col, y + row, ramp.step(idx));
    }
  }
}

/// 把一个面「已画区域」的下缘压一档，做出被遮挡处的接缝阴影。
///
/// 帽檐压在下缘 = 帽子有厚度；外套下摆压一档 = 衣服是罩在身体外的。
/// 逐列找最下面那个不透明像素，只动那一格 —— 形状不动，也不会误伤镂空。
void _shadowLowerEdge(
    PixelBuffer b, int x, int y, int w, int h, ui.Color edge) {
  for (var col = 0; col < w; col++) {
    for (var row = h - 1; row >= 0; row--) {
      if (!_opaque(b, x + col, y + row)) continue;
      b.set(x + col, y + row, edge);
      break;
    }
  }
}

/// 色阶模式的收尾层：噪声 + 材质交界描边。
///
/// 为什么放在所有零件画完之后：
/// - 噪声要读回已画好的像素，且只抖动不透明区域。零件层画的是轮廓与细节，
///   先加噪声会被后续 `b.fill` 的硬边覆盖掉，等于白做；
/// - 描边是「两个不同材质的交界」，必须等所有材质都落位才能判断哪里是交界。
///   在零件层各画各的描边，会得到互相打架的双层黑边。
///
/// 描边刻意很克制：只在「明度差足够大」的交界描一道 1px 稍深的边，
/// 而不是无脑给所有边缘描黑——像素皮肤里大面积黑边会让整体发脏。
void _finishRampDetail(PixelBuffer b, SkinRecipe r,
    {double bakeStrength = kSkinBakeStrength,
    double bakeAo = kSkinBakeAo,
    int bakeMinFaceWidth = kSkinBakeMinFaceWidth,
    bool lockOuter = false}) {
  final amount = r.noise;
  // 材质角色：噪点与笔触共用同一份判定（必须在 if (amount > 0) 之外算）。
  final roles = _noiseMaterialAware
      ? _materialRoles(_toneRecipe(r))
      : const <({int argb, String material})>[];

  // —— 噪声 ——
  // 分区加噪声而不是整图一次：salt 用不同值避免相邻区域抖动图案对齐。
  if (amount > 0) {
    const rects = <List<int>>[
      [8, 0, 8, 8], [16, 0, 8, 8], [0, 8, 8, 8], [8, 8, 8, 8],
      [16, 8, 8, 8], [24, 8, 8, 8], [20, 16, 8, 4], [28, 16, 8, 4],
      [16, 20, 4, 12], [20, 20, 8, 12], [28, 20, 4, 12], [32, 20, 8, 12],
      [40, 16, 4, 4], [44, 16, 4, 4],
      [40, 20, 4, 12], [44, 20, 4, 12], [48, 20, 4, 12], [52, 20, 4, 12],
      [32, 48, 4, 4], [36, 48, 4, 4],
      [32, 52, 4, 12], [36, 52, 4, 12], [40, 52, 4, 12], [44, 52, 4, 12],
      [0, 16, 4, 4], [4, 16, 4, 4],
      [0, 20, 4, 12], [4, 20, 4, 12], [8, 20, 4, 12], [12, 20, 4, 12],
      [16, 48, 4, 4], [20, 48, 4, 4],
      [16, 52, 4, 12], [20, 52, 4, 12], [24, 52, 4, 12], [28, 52, 4, 12],
      // ---- 外层壳 UV 区（v1.7.46 新增）----
      //
      // 原来这里只列了内层 36 个面，外层壳整整 36 个面一个都没加噪声。
      // 结果：内层有颗粒质感、外层是光滑纯色，两者放在一起时外层反而更
      // 「假」——因为它太干净了。这是内置皮肤层次感差的第二个主因。
      [32, 0, 8, 8], [40, 0, 8, 8], [32, 8, 8, 8], [40, 8, 8, 8],
      [48, 8, 8, 8], [56, 8, 8, 8],
      [20, 32, 8, 4], [28, 32, 8, 4],
      [16, 36, 4, 12], [20, 36, 8, 12], [28, 36, 4, 12], [32, 36, 8, 12],
      [40, 32, 4, 4], [44, 32, 4, 4],
      [40, 36, 4, 12], [44, 36, 4, 12], [48, 36, 4, 12], [52, 36, 4, 12],
      [0, 32, 4, 4], [4, 32, 4, 4],
      [0, 36, 4, 12], [4, 36, 4, 12], [8, 36, 4, 12], [12, 36, 4, 12],
      [48, 48, 4, 4], [52, 48, 4, 4],
      [48, 52, 4, 12], [52, 52, 4, 12], [56, 52, 4, 12], [60, 52, 4, 12],
    ];
    for (final rect in rects) {
      _applyNoiseByMaterial(b, rect[0], rect[1], rect[2], rect[3],
          amount: amount, salt: rect[0] * 7 + rect[1] * 3, roles: roles);
    }
  }

  // —— 材质笔触（挪到描边之后，见下方）——

  // —— 材质交界描边 ——
  // 走 ramp 配方时阈值抬到 0.34（详见 _strokeSeams 的说明），flat 配方
  // 维持 0.18 不变，保证历史外观不回退。
  //
  // 披风（paintCape）复用同一套描边，所以抽成独立函数。
  final spans = <List<int>>[
    [0, 8, 32, 8], // 头部整行
    [16, 20, 24, 12], // 身体
    [40, 20, 16, 12], // 右臂
    [32, 52, 16, 12], // 左臂
    [0, 20, 16, 12], // 右腿
    [16, 52, 16, 12], // 左腿
    // ---- 外层壳（v1.7.46 新增）----
    //
    // 外层壳的 UV 区原来完全不参与交界描边，所以外层的帽子/外套/袖子
    // 和内层之间没有分界线，视觉上粘成一片。补上这几段后，两层交界处
    // 会各压一道暗边，人眼读作「两个物体叠着」。
    //
    // 下面每个矩形都是某个部件的**完整 UV 包围盒**（六面合起来的最小外接
    // 矩形），坐标由 kOuterBlocks 推出来，不是随手估的：
    //   head     (32,0) w8 d8 h8  → 顶(40,0) 底(48,0) 右(32,8) 正(40,8)
    //                                 左(48,8) 背(56,8)  → x 32..64, y 0..16
    //   body     (16,32) w8 d4 h12 → x 16..40, y 32..48
    //   rightArm (40,32) w4 d4 h12 → x 40..56, y 32..48
    //   rightLeg (0,32)  w4 d4 h12 → x 0..16,  y 32..48
    //   leftArm  (48,48) w4 d4 h12 → x 48..64, y 48..64
    //   leftLeg  (0,48)  w4 d4 h12 → x 0..16,  y 48..64
    // 参考图模式（lockOuter）下外层不参与交界描边：外层色是照内层明暗
    // 结构染出来的，内层深色分区（腿心条、侧条）在浅色外层上仍保留较大
    // 明度差，描边会把这些列整条涂成 trim 深色，浅色外套/裤子变成黑白条码。
    if (!lockOuter) ...[
      [32, 0, 32, 16], // 头部外层
      [16, 32, 24, 16], // 身体外层
      [40, 32, 16, 16], // 右臂外层
      [0, 32, 16, 16], // 右腿外层
      [48, 48, 16, 16], // 左臂外层
      [0, 48, 16, 16], // 左腿外层
    ],
  ];
  // 正面脸 8×8 **不参与交界描边**：脸部所有「交界」都是我们自己画的五官
  // （暗眉、暗眼、嘴角），它们的明度差天然超过阈值，描边只会随机啃掉紧贴
  // 五官的皮肤格——而描边是单向扫描（只看左邻），于是两只眼睛之间那两列
  // 皮肤永远只有左列被压暗、右列保留，最终在脸正中留下一道 1px 的浅色竖带。
  // 逐层快照（MC_DEBUG_PASSES=1）里这条带正好在 01g_mask → 06_detail 之间
  // 出现，即本函数所为。脸的特征自带轮廓，不需要再补。
  if (kSkinSeamScale > 0) {
    _strokeSeams(b, spans,
        trim: r.color('trim'),
        threshold: 0.34,
        exclude: const [
          [8, 8, 8, 8], // 头部正面
        ]);
  }

  // detailed 眼睛必须在描边之后重画。
  //
  // 原因：_strokeSeams 在头部整行 (0,8,32,8) 上按「水平相邻明度差 > 0.34」
  // 描边。而 detailed 眼睛刻意用了四档明度（上睫毛深 / 眼睑高光 / 虹膜 /
  // 瞳孔更深），每一处阶梯都超过 0.34，于是眼睛内部被描了三四道黑边，
  // 整只眼碎成竖条。实测原始输出是「黑/高光/黑/虹膜/黑」的碎片。
  //
  // 这些阶梯是「眼睛内部的结构」，不是「材质交界」，本就不该被描边。
  // 所以在这里按最终色重画一次，覆盖掉描边留下的黑格。
  _repaintDetailedEyesAfterStroke(b, r);

  // —— 材质笔触：布褶 + 金属亮边 ——
  //
  // 三个「必须排在这里」的理由，都是踩过的：
  // 1. 不能写在 `if (amount > 0)` 里 —— 噪点强度是配方字段，`noise: 0` 的
  //    配方一条笔触都拿不到（第一版就这么白跑了）；
  // 2. 不能排在 `_strokeSeams` 之前 —— 亮边/暗边本身就是「相邻明度差 > 0.34」，
  //    描边会把我刚做的金属顶亮、底暗当成两块不同材质的交界，直接涂成 trim
  //    深色，胸徽左上一格变成纯黑方块；
  // 3. 不能在 `_bakeDirectionalLight` 之后 —— 烘焙是逐行乘性梯度，排在后面
  //    会把笔触再乘一遍，同一道褶在暗侧消失、亮侧过曝。
  if (_noiseMaterialAware && kSkinStrokeScale > 0) {
    final strokeRoles = _materialRoles(_toneRecipe(r));
    if (strokeRoles.isNotEmpty) {
      applyMaterialStrokes(b, roles: strokeRoles, salt: 0x5F3A);
    }
  }

  // —— 方向光烘焙 ——
  // 必须排在限色之前：限色会把一个面收敛到少量代表色，先烘焙出来的
  // 过渡阶梯会被当成「多余的颜色」压掉，等于白烘。排在眼睛重画之后，
  // 是为了让眼睛那四档明暗先落位、不被整体梯度改写。
  _bakeDirectionalLight(b,
      strength: bakeStrength, ao: bakeAo, minFaceWidth: bakeMinFaceWidth);

  // —— 接触阴影 ——
  // 排烘焙之后、限色之前：先让方向光把面内梯度铺好，再把「上方部件压住
  // 下方」的那几行压暗；限色最后把新增的暗档收进代表色里。
  _contactShadowPass(b, strength: _contactShadow);

  // 面内限色必须放在最后一步。
  //
  // 它要读回「已经带上噪声与描边」的最终像素再收敛色数，所以必须排在所有
  // 绘制动作之后；放在眼睛重画之前会把四档眼睛压成一档——那些明度阶梯正是
  // 要保护的「有意的层次」，不是噪点。
  //
  // 但眼睛所在的头部正面（8,8,8,8）恰恰是最需要的区域之一：脸 + 眼 + 眉 +
  // 嘴挤在 8×8 里，色数极易超限。所以下面把眼睛那几个像素显式豁免。
  if (r.colorLimit > 0) {
    _limitColorsPerFace(b, r.colorLimit, r);
  }

  // 锁盘噪声（A/B 开关）：限色之后再在「既有颜色的同色相两档」之间撒颗粒。
  // 放在限色之后是重点——它不会新增颜色，也就不会被下一次限色重排成斑块。
  if (_noisePaletteLocked) {
    applyPaletteLockedNoise(b, coverage: _lockGrainCoverage);
  }

  // 小件必须排在**限色之后**：
  //   * 排在外层之前——外层夹克整片覆盖躯干，纽扣一颗都看不见；
  //   * 排在限色之前——小件只有 3~8 个像素，会被面内限色当成噪点并回代表色，
  //     色相和明度全部丢失（实测三次都是这个问题，图上只剩一团近色）。
  // 它是「有意的结构细节」，和眼睛那四档明度同一性质，所以放在限色外。
  //
  // 对比基准取「外层夹克色」而不是 body.base：夹克整片盖在躯干上，小件实际
  // 坐在夹克上，用底色算明度差会挑出一个在夹克上仍然看不见的灰。
  final jacketName = r.outer.jacket;
  final onJacket =
      jacketName != 'none' && jacketName != 'auto' && jacketName.isNotEmpty;
  final detailBase = (onJacket ? r.color(jacketName) : null) ??
      r.color(r.body.base) ??
      const ui.Color(0xFF808080);
  _drawBodyDetail(b, r, detailBase);
  _snap('05c_bodyDetail', b);

  // —— 色阶自造 ——
  // 排在面内限色之后：限色会把微变体当多余颜色并回去。
  if (_microVariant > 0) {
    _microVariantPass(b, _microVariant);
  }

  // 整图明度缩放放最后：限色之后再整体平移，保证「代表色」不变、只改亮度
  // 位置（顺序反了等于把缩放产生的新色再吸回去，白做）。
  _applyGlobalShade(b, factor: _globalShade);
}
