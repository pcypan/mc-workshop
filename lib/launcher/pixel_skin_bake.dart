part of 'pixel_skin_painter.dart';

/// 方向光烘焙的默认强度：面内「顶亮 → 底暗」落差（最底一行压暗比例）。
/// 0 = 关闭。默认值由 `tools/skin_bake_sweep.ps1` 扫参后回填，不拍数。
const double kSkinBakeStrength = 0.16;

/// 接缝 AO 的默认强度（每个面最下 1 行再压暗的比例）。0 = 关闭。
const double kSkinBakeAo = 0.0;

/// 四肢外层色阶上限（臂/腿只有 4 像素宽，塞不下 5 阶）。
///
/// 由来（100 张 replacement 实测，见 `tools/edge_density_layers.py`）：
/// 内层边缘密度 0.917、真人 0.642，我们高出 43%，而整图色数只有 23（真人 57）
/// —— 不是颜色太多，是**颜色的空间分布太碎**。把 `rampSteps` 从 5 降到 1
/// 只测外层时，边缘密度从 0.895 掉到 0.816，是单项里最大的杠杆；但 8×12 的
/// 躯干正背面确实需要 3~4 阶才撑得起体积，所以不做全局降阶，只砍 4px 宽
/// 的四肢：4 列上排 5 阶，等于每一列换一档色，横向每步都是边。
const int kSkinLimbRampCap = 2;

/// 限色**之前**的自由抖动覆盖率，默认 0（v1.10.20 起关掉）。
///
/// 关掉的实测依据（`tools/noise_hue_ab.dart` + `tools/noise_ab_stats.dart`）：
/// 噪声排在 `_limitColorsPerFace` 之前，抖动出来的近似色随后会被色距闸门
/// 整个吸回 40 来个代表色，抖动结果基本没保住 —— 4 张皮肤换成同色相抖法后
/// 彩度/色相指标互有胜负、偏差都在 1~2 个单位内，观感无差别。真正留下的是
/// 「相邻两格恰好被吸到不同代表色」的随机斑块，也就是用户说的「颜色脏」。
///
/// 现在质感改由限色之后的 `applyPaletteLockedNoise` 提供（见
/// `_noisePaletteLocked`）：只在既有颜色之间换，色数不变、色相不变。
///
/// 设回 >0 仍可恢复旧行为，供扫参与对照。
const double kSkinNoiseCoverage = 0.0;

double _noiseCoverage = kSkinNoiseCoverage;

/// 覆盖噪声覆盖率（扫参 / 测试用）；传 null 回到默认。
void setNoiseCoverage(double? v) {
  _noiseCoverage = (v ?? kSkinNoiseCoverage).clamp(0.0, 1.0);
}

/// 是否按材质分级加噪声（默认开）。
///
/// 关掉就退回「全图一种 2×2 织纹」的旧行为——留给 A/B 对照与扫参用，
/// 也让「材质分级到底有没有变好看」这件事可以被截图验证而不是靠感觉。
bool _noiseMaterialAware = true;

void setNoiseMaterialAware(bool? v) {
  _noiseMaterialAware = v ?? true;
}

/// 噪声是否只在**同色相**上抖明度（默认开）。
///
/// 旧行为：正向抖动走 `lighten()`（朝白色混），把饱和度一起洗掉 ——
/// 一块饱和的玫红被抖出几粒发灰的粉，读起来就是「脏」。深色更明显：
/// #3A2230 混白后变成带灰的 #6B5A63，色相还在、饱和没了，像蒙了土。
///
/// 新行为：正负两侧都走 `scale()`（三通道同乘一个系数），色相与饱和度
/// 守恒，只是明度上下浮动几档；并把系数上限压到「最亮通道不撞 255」，
/// 避免黄色/皮肤色提亮时被钳平而偏色。
///
/// 这个开关留给 A/B 对照与扫参：置 false 回到旧的白混行为。
bool _noiseHueSafe = true;

void setNoiseHueSafe(bool? v) {
  _noiseHueSafe = v ?? true;
}

/// 是否在限色之后再补一次「锁盘噪声」（v1.10.20 起默认开）。
///
/// 关掉就是 v1.10.19 以前的行为：噪声在限色之前抖，随后被代表色重排成斑块。
/// 开着则做一次只换既有色的 2×2 颗粒（见 `applyPaletteLockedNoise`）：
/// 色数不变、色相不变，读作刻意的织纹，而不是蒙了土的脏斑。
bool _noisePaletteLocked = true;

void setNoisePaletteLocked(bool? v) {
  _noisePaletteLocked = v ?? true;
}

/// 锁盘颗粒的覆盖率：多少比例的 2×2 块会被换成「同色相、相邻一档」的既有色。
///
/// 0.30 更素（几乎只看得到大面平涂）、0.45 是当前默认、0.60 颗粒明显。
/// 可用 setLockGrainCoverage 注入，供扫参与人工挑档。
const double kSkinLockGrainCoverage = 0.45;

double _lockGrainCoverage = kSkinLockGrainCoverage;

void setLockGrainCoverage(double? v) {
  _lockGrainCoverage = (v ?? kSkinLockGrainCoverage).clamp(0.0, 1.0);
}


/// 全局限色的最小色距（`_colorDistanceSq` 量纲），默认见 `_limitGlobal`。
///
/// 这个值才是「色数上不去」的真正天花板：实测把配方 colorLimit 从 22 提到 32，
/// 成品色数只从 22 升到 24——因为真正决定保留几个颜色的是色距闸门（260），
/// 不是名额。放开到 0 则色数回到 678（等于没限色）。
const double kSkinMinColorDist = 110.0;

double _minColorDist = kSkinMinColorDist;

/// 覆盖最小色距（扫参 / 测试用）；传 null 回到默认。
void setMinColorDist(double? v) {
  _minColorDist = (v ?? kSkinMinColorDist).clamp(0.0, 4000.0);
}

/// 方向光烘焙的最小面宽：短边小于它的面跳过。
///
/// 4px 宽的面（臂/腿的正面与四个侧面）纵向插值本身没问题，但配合 2 阶色阶
/// 之后每一行都落在不同档位上，等于把「3 条横边」变成「11 条横边」。实测
/// 烘焙对内层密度的贡献是 0.855 → 0.917（+0.062），跳窄面就是砍掉这块。
const int kSkinBakeMinFaceWidth = 5;

/// 固定方向光烘焙：在**每个面内部**加一道「顶亮 → 底暗」的明度梯度，
/// 并在面的下缘压一行接缝 AO。
///
/// 为什么需要它（基线量出来的，不是拍的）：100 张新增皮肤平均亮度 127.8、
/// 暗像素(<64) 只有 20.1%；587 张 NameMC 手绘皮肤是 104.4 / 42.0%。
/// 差距不在配色（色相族我们 3、真人 2，我们反而更花），而在**暗部没压下去**
/// ——每个面内部近乎平涂。
///
/// 为什么是「面内梯度」而不是「按面朝向再乘一档」：面朝向的明暗已经由
/// [FaceLight] 在绘制阶段给过了（顶面最亮、背光面最暗）。这里再乘一遍会
/// 双重计光，亮面过曝、暗面糊死。缺的一直是面内部那一段渐变。
///
/// 为什么上下不对称（顶 +0.55×strength / 底 -strength）：光衰减比受光快，
/// 对称梯度只增加对比度、不改变整体明度，压不下平均亮度。
///
/// AO 只做在最下 1 行、且只压 4%~7%：64×64 上一个像素就是 1/16 格，
/// 四边全描会变成黑框，接缝也会发脏。这里只表达「上方有东西遮住」。
void _bakeDirectionalLight(PixelBuffer b,
    {double strength = kSkinBakeStrength,
    double ao = kSkinBakeAo,
    int minFaceWidth = kSkinBakeMinFaceWidth}) {
  if (strength <= 0 && ao <= 0) return;
  final topGain = strength * 0.55;
  for (final rect in _allFaceRects()) {
    final x = rect[0], y = rect[1], w = rect[2], h = rect[3];
    // 太窄的面跳过：4 列宽上做逐行插值，只会把色阶切得更碎。
    if (w < minFaceWidth || h < minFaceWidth) continue;
    for (var col = 0; col < w; col++) {
      // 逐列找已画区间：外层镂空、开襟都会让同一面里出现空列。
      var top = -1;
      var bot = -1;
      for (var row = 0; row < h; row++) {
        if (!_opaque(b, x + col, y + row)) continue;
        if (top < 0) top = row;
        bot = row;
      }
      if (top < 0) continue;
      final span = bot - top;
      for (var row = top; row <= bot; row++) {
        final c = b.get(x + col, y + row);
        if (c == null) continue;
        final t = span <= 0 ? 0.5 : (row - top) / span;
        var k = 1.0 + topGain - (topGain + strength) * t;
        if (ao > 0 && row == bot && row > top) k *= (1.0 - ao);
        b.set(x + col, y + row, PixelBuffer.scale(c, k));
      }
    }
  }
}

/// 接触阴影强度：每个面顶部 1 行按 0.55×、底部 1 行按 1×、倒数第 2 行按 0.5×
/// 压暗的比例。0 = 关闭。
///
/// 为什么加这一层：真人皮肤暗像素(<64) 占 42%，我们只有 27%；平均亮度真人
/// 104.4、我们 111.4。缺的不是整体压暗（那会把配色压脏），而是**部件之间的
/// 遮挡关系**——袖口压在手背上、下摆压在大腿上、领口压在胸口上。手绘里这些
/// 地方各有一道 1~2 像素的暗带，我们完全没画。
///
/// 关键性质：这些暗带全部贴着**已存在的面边界**，不新增任何边，所以边缘密度
/// 基本不动，只把亮度分布往暗侧推——正好对上我们缺的那两项指标。
///
/// 只压行、不做逐列插值：4px 宽的四肢面里逐行插值会把色阶切碎（烘焙已经
/// 踩过这个坑，见 kSkinBakeMinFaceWidth），压整行不会。
const double kSkinContactShadow = 0.0;

double _contactShadow = kSkinContactShadow;

/// 覆盖接触阴影强度（扫参 / 测试用）；传 null 回到默认。
void setContactShadow(double? v) {
  _contactShadow = (v ?? kSkinContactShadow).clamp(0.0, 1.0);
}

/// 逐面压「接触阴影」：顶 1 行 + 底 2 行。
///
/// 逐列先找这一列已画的区间（外层镂空、开襟会让面内出现空列），再压该列
/// 的顶行与底两行，所以镂空处不会凭空画出一条横线。
void _contactShadowPass(PixelBuffer b, {double strength = kSkinContactShadow}) {
  if (strength <= 0) return;
  for (final rect in _allFaceRects()) {
    final x = rect[0], y = rect[1], w = rect[2], h = rect[3];
    for (var col = 0; col < w; col++) {
      var top = -1;
      var bot = -1;
      for (var row = 0; row < h; row++) {
        if (!_opaque(b, x + col, y + row)) continue;
        if (top < 0) top = row;
        bot = row;
      }
      // 太薄的区间压完就只剩一条黑线，跳过。
      if (top < 0 || bot - top < 3) continue;
      _darkenPixel(b, x + col, y + top, strength * 0.55);
      _darkenPixel(b, x + col, y + bot, strength);
      _darkenPixel(b, x + col, y + bot - 1, strength * 0.5);
    }
  }
}

void _darkenPixel(PixelBuffer b, int x, int y, double amount) {
  final c = b.get(x, y);
  if (c == null) return;
  const maxDrop = 0.85;
  b.set(x, y, PixelBuffer.scale(c, 1.0 - amount.clamp(0.0, maxDrop)));
}

/// 整图明度缩放（1.0 = 不动）。
///
/// 和接触阴影的区别很关键：接触阴影是**面内压几行**，会新增内部明暗台阶，
/// 实测密度反而从 0.735 升到 0.779；整图缩放是**所有像素同比例**，不新增
/// 任何空间结构，只把亮度分布整体往暗侧平移。
///
/// 为什么需要它：真人平均亮度 104.4、我们 111.4，差的这 7 点如果靠局部阴影
/// 去补，代价是密度超标；靠整体平移则只改分布位置、不改分布形状，KL 会降。
const double kSkinGlobalShade = 0.96;

double _globalShade = kSkinGlobalShade;

/// 覆盖整图明度缩放（扫参 / 测试用）；传 null 回到默认。
void setGlobalShade(double? v) {
  _globalShade = (v ?? kSkinGlobalShade).clamp(0.5, 1.0);
}

void _applyGlobalShade(PixelBuffer b, {double factor = kSkinGlobalShade}) {
  if (factor >= 0.999) return;
  for (var y = 0; y < b.height; y++) {
    for (var x = 0; x < b.size; x++) {
      final c = b.get(x, y);
      if (c == null) continue;
      b.set(x, y, PixelBuffer.scale(c, factor));
    }
  }
}

/// 色阶自造（微变体）的像素覆盖率；0 = 关闭。
///
/// 为什么需要它（100 张实测 + `Output/hue_families.py`）：
///   色相族   我们 2.5 / 真人 2.0   —— 我们反而更多
///   明度档   我们 10  / 真人 7     —— 也更多
///   精确色数 我们 27  / 真人 91    —— 唯一的真差距（3.4 倍）
/// 而且把色距闸门从 260 放宽到 150，色数几乎不动（27→27、30→29）——
/// 说明限色器手里根本没有多余的颜色可并：配方只给 4~6 个源色（palette 四槽
/// + 肤色三档），绘制器一路把它们原样铺满整张图。
///
/// 真人皮肤的 91 个色，绝大部分是**同一色族里的细微变体**（每个像素和邻居
/// 差 1~3 级），不是更多色相。所以这里按坐标 hash 稀疏地给像素加 1~2 级
/// 明度偏移，把「4 个色铺满」变成「4 个色族各带一圈微变体」。
///
/// 必须排在面内限色之后：限色会把微变体当噪点并回去，等于白做。
const double kSkinMicroVariantCoverage = 0.0;

double _microVariant = kSkinMicroVariantCoverage;

/// 覆盖微变体覆盖率（扫参 / 测试用）；传 null 回到默认。
void setMicroVariant(double? v) {
  _microVariant = (v ?? kSkinMicroVariantCoverage).clamp(0.0, 1.0);
}

void _microVariantPass(PixelBuffer b, double coverage) {
  if (coverage <= 0) return;
  const seed = 0x165667B1;
  for (var y = 0; y < b.height; y++) {
    for (var x = 0; x < b.size; x++) {
      final c = b.get(x, y);
      if (c == null) continue;
      final v = c.toARGB32();
      final a = (v >> 24) & 0xFF;
      if (a == 0) continue;
      var hv = (x * 0x9E3779B1) ^ (y * 0x85EBCA77) ^ seed;
      hv = (hv ^ (hv >> 15)) * 0x2545F491;
      final ratio = ((hv >> 7) & 0xFFFF) / 65535.0;
      if (ratio >= coverage) continue;
      final step = 1 + ((hv >> 3) & 1); // 1~2 级
      final d = ((hv >> 5) & 1) == 1 ? step : -step;
      final r = ((v >> 16) & 0xFF) + d;
      final g = ((v >> 8) & 0xFF) + d;
      final bl = (v & 0xFF) + d;
      b.set(
          x,
          y,
          ui.Color.fromARGB(a, r.clamp(0, 255), g.clamp(0, 255),
              bl.clamp(0, 255)));
    }
  }
}
