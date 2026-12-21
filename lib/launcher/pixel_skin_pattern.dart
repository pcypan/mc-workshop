part of 'pixel_skin_painter.dart';

/// 在矩形区域 [x,y,w,h] 内叠加像素纹样。
///
/// 纹样是配方表达力里缺得最狠的一块：纯色分区画不出格纹衬衫、条纹 T 恤、
/// 菱形鳞甲、波点裙，而这些恰恰是角色辨识度的主要来源。实现上只叠加一种
/// 颜色，周期 [scale] 以像素为单位，[mirror] 为真时按区域宽度镜像横坐标，
/// 保证正面/背面花纹左右对称——不对称的花纹一眼就能看出是机器乱填的。
///
/// 取值：none / stripeH（横条）/ stripeV（竖条）/ checker（棋盘）/
/// plaid（格纹，交叉处压暗）/ dots（波点）/ diamond（菱形）/ hem（下摆一圈）。
void applyPattern(
  PixelBuffer b,
  int x,
  int y,
  int w,
  int h,
  String kind,
  ui.Color color,
  int scale, {
  bool mirror = false,
}) {
  if (kind.isEmpty || kind == 'none' || w <= 0 || h <= 0) return;
  final s = scale < 1 ? 1 : (scale > 6 ? 6 : scale);
  final plaid = kind == 'plaid';
  final shadow = PixelBuffer.darken(color, 0.72);
  for (var row = 0; row < h; row++) {
    for (var col = 0; col < w; col++) {
      final cx = mirror ? w - 1 - col : col;
      final bandRow = (row ~/ s) % 2 == 1;
      final bandCol = (cx ~/ s) % 2 == 1;
      var hit = false;
      var dark = false;
      if (kind == 'stripeH') {
        hit = bandRow;
      } else if (kind == 'stripeV') {
        hit = bandCol;
      } else if (kind == 'checker') {
        hit = ((cx ~/ s) + (row ~/ s)) % 2 == 1;
      } else if (plaid) {
        hit = bandRow || bandCol;
        dark = bandRow && bandCol;
      } else if (kind == 'dots') {
        // 每 (s+1) 像素落一个点，留出底色间隙。
        hit = cx % (s + 1) == 1 && row % (s + 1) == 1;
      } else if (kind == 'diamond') {
        // 错位菱形鳞甲：上下排菱形左右错开一半，读起来像鳞片叠压，
        // 而不是整齐的铆钉格。2px 尺度上画不出尖角，胜在密排后像锁甲。
        final period = 2 * s;
        final shift = (row ~/ period) % 2 == 0 ? 0 : s;
        final mx = (cx + shift) % period;
        final my = row % period;
        hit = (mx - s).abs() + (my - s).abs() <= s - 1;
      } else if (kind == 'hem') {
        hit = row >= h - s;
      }
      if (hit) b.set(x + col, y + row, dark ? shadow : color);
    }
  }
}

/// 叠加确定性噪声，打破大块纯色区域的死平感。
///
/// 真实手绘皮肤之所以耐看，很大程度因为每个色面里都有极轻微的明度抖动
/// （布料纤维、金属反光、皮肤纹理）。实测我们生成的皮肤每张只有 8–12 种
/// 颜色，而真实皮肤有 124–672 种——大部分差值就来自这种微抖动。
///
/// 实现要求可复现：同一个配方每次生成必须完全一致，否则皮肤「每次都不一样」
/// 会让人无法接受。所以这里用坐标哈希而不是随机数——(x,y,salt) 决定抖动值，
/// 与运行时机无关。
///
/// 幅度刻意很小（默认 ±7% 明度）：够打破平涂，又不至于看成噪点或脏色。
/// 只作用于 [x,y,w,h] 内已不透明的像素，不会把透明区染上颜色。
/// 噪声的材质模式：不同材质在像素画里的「颗粒」形状不一样。
///
/// 以前全图只有一种 2×2 抖动，等于给丝绸、皮革、黄铜都糊了同一层砂纸；
/// 而这些面的大小、稀疏度、方向感本是区分材质的主要线索。
/// - [kNoiseFabric] 布：2×2 织纹块（原行为，默认值）
/// - [kNoiseLeather] 皮革：1px 稀疏散点，幅度略大、覆盖率低
/// - [kNoiseMetal] 金属：3×1 横向刷痕，读起来有轧制方向
/// - [kNoiseSkin] 皮肤：1px 极轻抖动，几乎看不出颗粒
/// - [kNoiseHair] 头发：1×2 竖向纹理，顺着头发生长方向
/// - [kNoiseEmissive] 发光件：完全不抖（一点砂纸都会被读成脏）
const String kNoiseFabric = 'fabric';
const String kNoiseLeather = 'leather';
const String kNoiseMetal = 'metal';
const String kNoiseSkin = 'skin';
const String kNoiseHair = 'hair';
const String kNoiseEmissive = 'emissive';

void applyNoise(
  PixelBuffer b,
  int x,
  int y,
  int w,
  int h, {
  double amount = 0.07,
  int salt = 0,
  String material = kNoiseFabric,
  /// 只抖满足条件的像素（按材质分区时用）；null 表示整片都抖。
  bool Function(int px, int py)? only,
}) {
  if (amount <= 0) return;
  if (material == kNoiseEmissive) return;

  // 每种材质的采样形状与强度：块越大越像织纹，1px 越像散点，
  // 3×1 横向块读作金属刷痕。
  var blockW = 2, blockH = 2;
  var covMul = 1.0, ampMul = 1.0;
  if (material == kNoiseLeather) {
    blockW = 1;
    blockH = 1;
    covMul = 0.55;
    ampMul = 1.25;
  } else if (material == kNoiseMetal) {
    blockW = 3;
    blockH = 1;
    covMul = 0.85;
    ampMul = 0.80;
  } else if (material == kNoiseSkin) {
    blockW = 1;
    blockH = 1;
    covMul = 1.05;
    ampMul = 0.60;
  } else if (material == kNoiseHair) {
    blockW = 1;
    blockH = 2;
    covMul = 0.90;
    ampMul = 0.85;
  }
  final coverage = (_noiseCoverage * covMul).clamp(0.0, 1.0);
  final amp = amount * ampMul;

  for (var row = 0; row < h; row++) {
    for (var col = 0; col < w; col++) {
      final px = x + col, py = y + row;
      if (only != null && !only(px, py)) continue;
      final cur = b.get(px, py);
      if (cur == null) continue;
      // 只抖动不透明像素；半透明（外层衣物边角）保持原样，避免出现脏边。
      if (((cur.toARGB32() >> 24) & 0xFF) < 200) continue;
      // 坐标哈希：确定性，同一坐标永远得到同一个值。
      //
      // **按 2×2 取整后再哈希**，让四个像素共用同一个抖动值。旧版逐像素
      // 独立抖动，等于在每一档色阶上撒细盐：一档 0.55 会被抹成
      // 0.55/0.56/0.57/0.58… 十几个近似色，人眼分不出，只读成「糊」和
      // 「磨砂塑料」。按 2×2 成块后同样的抖动读作「材质颗粒」（像素画里
      // 常见的 checker 纹理），既保留质感又不打乱色阶。
      final n = _coordHash(px ~/ blockW, py ~/ blockH, salt);
      // 覆盖率：块级抽稀（见 kSkinNoiseCoverage）。用另一套 salt 单独掷骰，
      // 保证「抖哪些块」与「抖多少」互不相关，否则会退化成有规律的图案。
      // 抽样用与分块相同的坐标，同一块内像素共命运，不会出现半块抖半块不抖。
      if (_coordHash(px ~/ blockW, py ~/ blockH, salt + 977) > coverage) {
        continue;
      }
      // 映射到 [-1, 1]，多数坐标落在 0 附近，形成自然抖动而非均匀噪点。
      final delta = (n - 0.5) * 2 * amp;
      b.set(px, py, _noiseShade(cur, delta));
    }
  }
}

/// 按 [delta]（正负都在 ±amp 内）抖明度。
///
/// 默认（[_noiseHueSafe]）走「同色相」：三个通道同乘一个系数，色相与
/// 饱和度不变，只有明度上浮/下沉几档；系数还会被压到「最亮通道不撞
/// 255」，否则黄、肤色这类高亮度色一提亮就被钳平，红绿一起顶到顶，
/// 反而偏成白/偏色。
///
/// 关掉开关即旧行为：正向 `lighten()` 朝白色混（饱和度被洗掉，读作脏），
/// 负向 `darken()` 乘系数。留给 A/B 对照。
ui.Color _noiseShade(ui.Color cur, double delta) {
  if (!_noiseHueSafe) {
    return delta >= 0
        ? PixelBuffer.lighten(cur, delta)
        : PixelBuffer.darken(cur, 1 + delta);
  }
  var f = 1 + delta;
  if (f > 1) {
    final v = cur.toARGB32();
    final r = (v >> 16) & 0xFF;
    final g = (v >> 8) & 0xFF;
    final b = v & 0xFF;
    var top = r;
    if (g > top) top = g;
    if (b > top) top = b;
    if (top > 0) {
      final headroom = 255 / top;
      if (f > headroom) f = headroom;
    }
  }
  if ((f - 1).abs() < 0.004) return cur;
  return PixelBuffer.scale(cur, f);
}

/// 配方里各材质角色的色值表：(颜色, 噪声模式)。
///
/// 传进来的必须是**着色后**的配方（`_toneRecipe` 的结果），此时 `'auto'` /
/// `'none'` / 调色板键都已解析成具体色值，`color()` 才能给出真正的颜色。
///
/// 只收「材质特征明确」的角色：扣具/胸徽/腕环是金属，靴/腰带/袖口是皮革，
/// 脸是皮肤，头发有自己的方向感，发光件干脆不抖。其余（大面积底布、条纹）
/// 不登记，落到默认的布料织纹上。
List<({int argb, String material})> _materialRoles(SkinRecipe t) {
  final out = <({int argb, String material})>[];
  void add(String key, String material) {
    if (key.isEmpty || key == 'none') return;
    final c = t.color(key);
    if (c == null) return;
    if (((c.toARGB32() >> 24) & 0xFF) < 200) return;
    out.add((argb: c.toARGB32(), material: material));
  }

  // 发光件：抖动会被读成脏点，一律不碰。
  add(t.head.crest, kNoiseEmissive);
  add(t.head.foreheadGem, kNoiseEmissive);
  // 金属：轧制刷痕。
  add(t.body.emblem, kNoiseMetal);
  add(t.outer.buckle, kNoiseMetal);
  add(t.outer.chestEmblem, kNoiseMetal);
  add(t.outer.hatTrim, kNoiseMetal);
  add(t.arms.wrist, kNoiseMetal);
  add(t.cape.trim, kNoiseMetal);
  add(t.cape.emblem, kNoiseMetal);
  // 皮革：稀疏散点。
  add(t.legs.boot, kNoiseLeather);
  add(t.legs.belt, kNoiseLeather);
  add(t.outer.belt, kNoiseLeather);
  add(t.outer.cuffs, kNoiseLeather);
  add(t.outer.sash, kNoiseLeather);
  // 皮肤与头发。
  add(t.head.base, kNoiseSkin);
  add(t.head.jaw, kNoiseSkin);
  add(t.head.hairHex, kNoiseHair);
  return out;
}

/// 限色之后才跑的「锁盘噪声」：只把像素换成**图里已经存在的颜色**。
///
/// 为什么需要第二段噪声：限色之前的自由抖动会把一档布色抖出十几个近似色，
/// 随后 `_limitColorsPerFace` 按色距把它们吸到代表色上——抖动被压成了**随机
/// 的色块**，两块相邻的 2×2 恰好吸到不同代表色时，肉眼看到的就是「蒙了土的
/// 斑块」。这就是「颜色脏」的真正来源：不是抖得多，而是抖完又被重排。
///
/// 这段噪声反过来做：先看整张图最终有哪几种色，再只在「色相相同、明度差
/// 8~40」的两种既有色之间做 2×2 棋盘式替换。结果：
///   * 色数不变（不新增颜色，色距不会塌）；
///   * 色相不变（只在同色相的明暗两档之间换）；
///   * 读作刻意的织纹/颗粒，而不是脏斑。
/// 锁盘颗粒「候选色对」的放行闸门，默认值即线上值；仅扫参工具会改它。
/// 放宽这几项 = 允许更多「同材质相邻明暗档」进候选，颗粒才铺得开。
double _lgHueTol = 12.0; // 色相 ≤ 12°
double _lgLightLo = 0.78; // 明度比下限
double _lgLightHi = 1.26; // 明度比上限
double _lgChromaTol = 24.0; // 彩度差
int _lgMinCount = 4; // 该色在图里至少出现次数

/// 扫参入口：传 null 的项恢复默认。
void setLockGrainCandidates({
  double? hueTol,
  double? lightLo,
  double? lightHi,
  double? chromaTol,
  int? minCount,
}) {
  _lgHueTol = hueTol ?? 12.0;
  _lgLightLo = lightLo ?? 0.78;
  _lgLightHi = lightHi ?? 1.26;
  _lgChromaTol = chromaTol ?? 24.0;
  _lgMinCount = minCount ?? 4;
}

void applyPaletteLockedNoise(
  PixelBuffer b, {
  double coverage = 0.45,
  int salt = 0x9E37,
}) {
  if (coverage <= 0) return;
  final w = b.size, h = b.height;

  // 收集图中已有的不透明色（按明度排序，方便找「相邻一档」）。
  final byValue = <int, List<int>>{};
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      final c = b.get(x, y);
      if (c == null) continue;
      final v = c.toARGB32();
      if (((v >> 24) & 0xFF) < 200) continue;
      final r = (v >> 16) & 0xFF, g = (v >> 8) & 0xFF, bl = v & 0xFF;
      final lum = (r * 3 + g * 6 + bl) ~/ 10;
      (byValue[lum] ??= <int>[]).add(v);
    }
  }
  final levels = byValue.keys.toList()..sort();
  if (levels.length < 2) return;

  int hueOf(int v) {
    final r = (v >> 16) & 0xFF, g = (v >> 8) & 0xFF, bl = v & 0xFF;
    final mx = r > g ? (r > bl ? r : bl) : (g > bl ? g : bl);
    final mn = r < g ? (r < bl ? r : bl) : (g < bl ? g : bl);
    if (mx == mn) return -1;
    final d = (mx - mn).toDouble();
    double hh;
    if (mx == r) {
      hh = ((g - bl) / d) % 6;
    } else if (mx == g) {
      hh = (bl - r) / d + 2;
    } else {
      hh = (r - g) / d + 4;
    }
    hh *= 60;
    return (hh < 0 ? hh + 360 : hh).round();
  }

  int hueDist(int a, int c) {
    if (a < 0 || c < 0) return 999;
    final d = (a - c).abs();
    return d > 180 ? 360 - d : d;
  }

  // 2×2 块网格，与 applyNoise 同一套坐标哈希，纹理位置不会跳。
  for (var by = 0; by < h; by += 2) {
    for (var bx = 0; bx < w; bx += 2) {
      if (_coordHash(bx ~/ 2, by ~/ 2, salt + 977) > coverage) continue;
      final cur = b.get(bx, by);
      if (cur == null) continue;
      final v = cur.toARGB32();
      if (((v >> 24) & 0xFF) < 200) continue;
      final r = (v >> 16) & 0xFF, g = (v >> 8) & 0xFF, bl = v & 0xFF;
      final lum = (r * 3 + g * 6 + bl) ~/ 10;
      final hue = hueOf(v);

      // 在既有色里找「同一档材质、只差一小阶明度」的候选：
      //   * 色相 ≤ 12°（同色相，不换色系）
      //   * 明度比值 0.78~1.26（相邻一阶，不会跳到黑或跳到高光）
      //   * 彩度差 ≤ 24（同饱和度，避免把布料换成金属）
      //   * 该色在图里至少出现 4 次（偶发色不当纹理）
      final cands = <int>[];
      for (final lv in levels) {
        if (lum == 0) continue;
        final ratio = lv / lum;
        if (ratio < _lgLightLo || ratio > _lgLightHi) continue;
        if (byValue[lv]!.length < _lgMinCount) continue;
        for (final cv in byValue[lv]!) {
          if (cv == v) continue;
          if (hueDist(hue, hueOf(cv)) > _lgHueTol) continue;
          final cr = (cv >> 16) & 0xFF, cg = (cv >> 8) & 0xFF, cb2 = cv & 0xFF;
          final cmx = cr > cg ? (cr > cb2 ? cr : cb2) : (cg > cb2 ? cg : cb2);
          final cmn = cr < cg ? (cr < cb2 ? cr : cb2) : (cg < cb2 ? cg : cb2);
          final mxC = r > g ? (r > bl ? r : bl) : (g > bl ? g : bl);
          final mnC = r < g ? (r < bl ? r : bl) : (g < bl ? g : bl);
          if (((cmx - cmn) - (mxC - mnC)).abs() > _lgChromaTol) continue;
          cands.add(cv);
          if (cands.length > 12) break;
        }
        if (cands.length > 12) break;
      }
      if (cands.isEmpty) continue;
      final pick =
          cands[(_coordHash(bx, by, salt + 1531) * cands.length).floor() %
              cands.length];
      // 整块换色：块内 4 个像素共命运，读作方形颗粒。
      for (var dy = 0; dy < 2; dy++) {
        for (var dx = 0; dx < 2; dx++) {
          final px = bx + dx, py = by + dy;
          if (px >= w || py >= h) continue;
          final c = b.get(px, py);
          if (c == null) continue;
          if (((c.toARGB32() >> 24) & 0xFF) < 200) continue;
          if (c.toARGB32() != v) continue; // 只换同色像素，边界不动
          b.set(px, py, ui.Color(pick));
        }
      }
    }
  }
}

/// 按「像素离哪个材质色最近」分区加噪声。
/// 为什么不按 UV 矩形指定材质：一个面里同时有底布、金属扣、发光件，
/// 按面一刀切只能取最粗的那个。按颜色归角色，等于让「配方里写成什么
/// 材质的颜色」自己决定颗粒形状——同一块胸口，底布是织纹、胸徽是刷痕。
///
/// 离所有角色都远（色阶中间档、花纹色）的像素按布料处理，避免把渐变
/// 过渡档误判成金属。
void _applyNoiseByMaterial(
  PixelBuffer b,
  int x,
  int y,
  int w,
  int h, {
  required double amount,
  required int salt,
  required List<({int argb, String material})> roles,
}) {
  if (roles.isEmpty) {
    applyNoise(b, x, y, w, h, amount: amount, salt: salt);
    return;
  }
  String matAt(int px, int py) => _materialAt(b, px, py, roles);

  // 分材质各扫一遍：同一材质连续取样，噪声块不会在分区边界被切断。
  // salt 各不相同，避免不同材质碰巧落到同一张抖动图上（会读成整片在抖）。
  const salts = <String, int>{
    kNoiseLeather: 11,
    kNoiseMetal: 23,
    kNoiseSkin: 37,
    kNoiseHair: 53,
    kNoiseFabric: 0,
  };
  salts.forEach((material, extra) {
    applyNoise(b, x, y, w, h,
        amount: amount,
        salt: salt + extra,
        material: material,
        only: (px, py) => matAt(px, py) == material);
  });
}

/// 按「像素离哪个材质色最近」判材质。离所有角色都远时按布料算 —— 色阶
/// 中间档、花纹色都是布，误判成金属会画出一条横贯的亮线。
///
/// 抽成顶层函数是因为「笔触」那一层也要用同一套判定：噪点和褶皱必须对同一
/// 块像素得出一致的材质，否则会出现「布料区域里冒出一道金属高光」。
String _materialAt(
  PixelBuffer b,
  int px,
  int py,
  List<({int argb, String material})> roles,
) {
  if (roles.isEmpty) return kNoiseFabric;
  final c = b.get(px, py);
  if (c == null) return kNoiseFabric;
  const farAway = 2400; // 三个通道各差 ~28 以上就算「不是这个材质」
  final v = c.toARGB32();
  final pr = (v >> 16) & 0xFF, pg = (v >> 8) & 0xFF, pb = v & 0xFF;
  var best = 1 << 30;
  var mat = kNoiseFabric;
  for (final role in roles) {
    final rr = (role.argb >> 16) & 0xFF;
    final rg = (role.argb >> 8) & 0xFF;
    final rb = role.argb & 0xFF;
    final d = (pr - rr) * (pr - rr) +
        (pg - rg) * (pg - rg) +
        (pb - rb) * (pb - rb);
    if (d < best) {
      best = d;
      mat = role.material;
    }
  }
  return best > farAway ? kNoiseFabric : mat;
}

/// 褶皱压暗的强度（乘性）。
/// 材质笔触（布褶暗线 / 金属亮边）的全局开关。1 = 原行为，0 = 一笔不画。
///
/// 实验用：自研内层同一行相邻像素的明度跳变率 0.255、真人 0.141。关掉横向渐变
/// 只降到 0.233、关掉垂直结构光只到 0.250，说明主因不是「面内平滑渐变跨档」，
/// 而是**叠加在平滑底色上的 1px 硬笔触**——每道褶线/亮边都在行内制造一次大跳变。
double kSkinStrokeScale = 1.0;

/// 接缝描边（`_strokeSeams`）的全局开关。1 = 原行为，0 = 关闭。
double kSkinSeamScale = 1.0;

const double kSkinFoldDarken = 0.86;
/// 褶皱下侧的提亮强度（乘性，>1 提亮）。
const double kSkinFoldLift = 1.06;

/// 金属顶边高光强度（乘性）。
const double kSkinMetalSheen = 1.18;

/// 金属底边压暗强度（乘性）。
const double kSkinMetalShade = 0.82;

/// 程序化笔触：布料褶皱 + 金属高光。
///
/// 噪点只解决「这块不是纯色」，解决不了「这块是软的还是硬的」。两种材质在
/// 像素画里靠**笔触方向**区分，而不是靠颗粒：
/// - 布料：一道 1px 宽的对角折线，线下侧提亮一点。人眼读作「布被撑起又塌下」；
/// - 金属：沿金属区域的**顶边**提亮一行、底边压暗一行，读作「轧制过的亮边」。
///
/// 每个面的折线起点由 salt 决定，同一配方每次都一样，不会出现「重画一次换个
/// 皱纹位置」的漂移。落笔前逐像素判材质：布料区不会被画出金属亮线。
void applyMaterialStrokes(
  PixelBuffer b, {
  required List<({int argb, String material})> roles,
  required int salt,
}) {
  // 只在这些面上下笔：正面/背面才是玩家看得最久的地方；侧面只有 4px 宽，
  // 一条折线就占掉四分之一，画了反而更乱。坐标由 UV 表推出来。
  const rects = <List<int>>[
    [20, 20, 8, 12], // 躯干正面
    [32, 20, 8, 12], // 躯干背面
    [44, 20, 4, 12], // 右臂正面
    [36, 52, 4, 12], // 左臂正面
    [4, 20, 4, 12], // 右腿正面
    [20, 52, 4, 12], // 左腿正面
  ];
  for (var i = 0; i < rects.length; i++) {
    final r = rects[i];
    _clothFold(b, r[0], r[1], r[2], r[3], roles, salt + i * 31);
    _metalBevel(b, r[0], r[1], r[2], r[3], roles);
  }
}

/// 一道对角折痕：从矩形上沿三分之一处起斜向下，每两行右移一格。
void _clothFold(
  PixelBuffer b,
  int x,
  int y,
  int w,
  int h,
  List<({int argb, String material})> roles,
  int salt,
) {
  if (w < 3 || h < 8) return;
  final phase = (_coordHash(x, y, salt) * (w - 1)).floor();
  final startX = x + phase.clamp(1, w - 2);
  final startY = y + 2 + (_coordHash(x, y, salt + 7) * 2).floor();
  final steps = h - 4;
  for (var s = 0; s < steps; s++) {
    final px = startX + (s ~/ 2) - ((s ~/ 6) * 1);
    final py = startY + s;
    if (px < x + 1 || px > x + w - 2) break;
    if (py >= y + h - 1) break;
    final mat = _materialAt(b, px, py, roles);
    if (mat != kNoiseFabric && mat != kNoiseLeather) continue;
    final cur = b.get(px, py);
    if (cur == null || ((cur.toARGB32() >> 24) & 0xFF) < 200) continue;
    b.set(px, py, PixelBuffer.darken(cur, kSkinFoldDarken));
    // 折痕下侧提亮一格：只提亮一档，太亮会被读成高光而不是布面的转折。
    final below = b.get(px, py + 1);
    if (below != null && ((below.toARGB32() >> 24) & 0xFF) >= 200) {
      if (_materialAt(b, px, py + 1, roles) == mat) {
        b.set(px, py + 1, PixelBuffer.lighten(below, kSkinFoldLift - 1));
      }
    }
  }
}

/// 金属亮边：每列金属像素的最上一格提亮、最下一格压暗。
///
/// 逐列而不是逐块，是因为金属件（扣具、胸徽、帽檐）形状零碎，按矩形描绘边
/// 会画到布料上去；逐列找「这一列哪里开始是金属」反而稳。
void _metalBevel(
  PixelBuffer b,
  int x,
  int y,
  int w,
  int h,
  List<({int argb, String material})> roles,
) {
  if (roles.isEmpty) return;
  for (var px = x; px < x + w; px++) {
    int? top;
    int? bottom;
    for (var py = y; py < y + h; py++) {
      if (_materialAt(b, px, py, roles) != kNoiseMetal) continue;
      top ??= py;
      bottom = py;
    }
    if (top == null || bottom == null) continue;
    final ct = b.get(px, top);
    if (ct != null) {
      b.set(px, top, PixelBuffer.scale(ct, kSkinMetalSheen));
    }
    if (bottom != top) {
      final cb = b.get(px, bottom);
      if (cb != null) {
        b.set(px, bottom, PixelBuffer.scale(cb, kSkinMetalShade));
      }
    }
  }
}

/// 确定性坐标哈希，返回 0..1 的小数。
///
/// 用整数混合（而非 sin/fract 那种浮点杂凑），保证跨平台一致——
/// 同一配方在 Windows / 测试环境生成的皮肤必须字节相同。
/// 一个颜色的感知明度（0..1），与 _strokeSeams / 体检脚本用同一套权重。
double _lumOf(ui.Color c) {
  final v = c.toARGB32();
  return (0.299 * ((v >> 16) & 0xFF) +
          0.587 * ((v >> 8) & 0xFF) +
          0.114 * (v & 0xFF)) /
      255;
}

/// 像素缓冲里某矩形区域的平均明度（只算不透明像素）；全透明返回 -1。
///
/// 用于「眼睛要相对脸部拉开明度」这类自适应判断：必须在脸部底色画完之后
/// 才调，读到的才是真实脸色（含色阶与噪声）。
double _regionLum(PixelBuffer b, int x, int y, int w, int h) {
  var sum = 0.0;
  var n = 0;
  for (var yy = y; yy < y + h; yy++) {
    for (var xx = x; xx < x + w; xx++) {
      final c = b.get(xx, yy);
      if (c == null) continue;
      if (((c.toARGB32() >> 24) & 0xFF) < 200) continue;
      sum += _lumOf(c);
      n++;
    }
  }
  return n == 0 ? -1 : sum / n;
}

double _coordHash(int x, int y, int salt) {
  var h = (x * 374761393 + y * 668265263 + salt * 2147483647) & 0xFFFFFFFF;
  h = ((h ^ (h >> 13)) * 1274126177) & 0xFFFFFFFF;
  h = h ^ (h >> 16);
  return (h & 0xFFFFFF) / 16777215.0;
}

/// 把一块矩形擦成全透明（用于头盔挖眼睛窗口）。
void _clearRect(PixelBuffer b, int x, int y, int w, int h) {
  for (var row = y; row < y + h; row++) {
    for (var col = x; col < x + w; col++) {
      b.set(col, row, const ui.Color(0x00000000));
    }
  }
}
