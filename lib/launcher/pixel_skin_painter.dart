/// 按 Minecraft 64×64 UV 坐标精确绘制皮肤（豆包 make_tiga_skin.py 的 Dart 版）。
///
/// 与「文生图拆件」的本质区别：这里是按 UV 坐标一个像素一个像素填色块，
/// 头(8,8) / 身(20,20) / 右臂(44,20) / 左臂(36,52) / 右腿(4,20) / 左腿(20,52)
/// 六面齐全，边缘硬朗、配色统一、背面镜像对称——效果等同手绘像素皮肤。
///
/// 全程离线，只依赖 dart:ui 的像素缓冲与 PNG 编码，不联网、不调用任何模型。
library;

import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

import '../core/skin_recipe.dart';

/// 64×64 RGBA 像素缓冲，支持硬边填色（无抗锯齿）。
class PixelBuffer {
  /// [size] 为宽度；披风用 64×32 时传 [height] = 32，皮肤用默认 64×64。
  PixelBuffer([this.size = 64, int? height])
      : height = height ?? size,
        _data = Uint8List(size * (height ?? size) * 4);

  final int size;
  final int height;
  final Uint8List _data;

  /// 写一个像素（越界忽略）。
  void set(int x, int y, ui.Color color) {
    if (x < 0 || y < 0 || x >= size || y >= height) return;
    final i = (y * size + x) * 4;
    final v = color.toARGB32();
    _data[i] = (v >> 16) & 0xFF;
    _data[i + 1] = (v >> 8) & 0xFF;
    _data[i + 2] = v & 0xFF;
    _data[i + 3] = (v >> 24) & 0xFF;
  }

  /// 读一个像素；越界返回 null（用于噪声/描边这类需要回读的处理）。
  ui.Color? get(int x, int y) {
    if (x < 0 || y < 0 || x >= size || y >= height) return null;
    final i = (y * size + x) * 4;
    return ui.Color.fromARGB(
        _data[i + 3], _data[i], _data[i + 1], _data[i + 2]);
  }

  /// 填一个矩形色块（硬边）。
  void fill(int x, int y, int w, int h, ui.Color color) {
    for (var row = y; row < y + h; row++) {
      for (var col = x; col < x + w; col++) {
        set(col, row, color);
      }
    }
  }

/// 颜色变暗（用于腿中央条纹的暗部，豆包脚本的 RED_DK）。
  static ui.Color darken(ui.Color c, [double factor = 0.72]) {
    final v = c.toARGB32();
    final a = (v >> 24) & 0xFF;
    final r = ((v >> 16) & 0xFF) * factor;
    final g = ((v >> 8) & 0xFF) * factor;
    final bl = (v & 0xFF) * factor;
    return ui.Color(
      (a << 24) |
          (r.round().clamp(0, 255) << 16) |
          (g.round().clamp(0, 255) << 8) |
          bl.round().clamp(0, 255),
    );
  }

  /// 按比例提亮（保持色相）：每个通道乘以 [factor]，超出上限就钳住。
  ///
  /// 与 [lighten] 的区别：[lighten] 是「朝白色混」，会把深色的色相洗掉
  /// （#2E1B0C 混 34% 白 → #75685F 的灰）；这里是「调亮」，深棕还是深棕。
  /// 光照本来就该这样算，皮肤里的深色皮革/头发用它才不会变成灰板。
  static ui.Color scale(ui.Color c, double factor) {
    final v = c.toARGB32();
    final a = (v >> 24) & 0xFF;
    int ch(int s) => (((v >> s) & 0xFF) * factor).round().clamp(0, 255);
    return ui.Color(
      (a << 24) | (ch(16) << 16) | (ch(8) << 8) | ch(0),
    );
  }

  /// 颜色变亮（按比例向白色靠近）。
  static ui.Color lighten(ui.Color c, [double factor = 0.25]) {
    final v = c.toARGB32();
    final a = (v >> 24) & 0xFF;
    int up(int ch) => (ch + (255 - ch) * factor).round().clamp(0, 255);
    return ui.Color(
      (a << 24) |
          (up((v >> 16) & 0xFF) << 16) |
          (up((v >> 8) & 0xFF) << 8) |
          up(v & 0xFF),
    );
  }

  /// 编码为 PNG 字节。
  Future<Uint8List> toPng() async => encodeRgbaToPng(_data, size, height);

  /// 复制一份当前像素（调试逐层导出用）。
  Uint8List snapshotBytes() => Uint8List.fromList(_data);
}

/// 把 RGBA 字节编码成 PNG。给 [PixelBuffer.toPng] 和逐层调试导出共用。
Future<Uint8List> encodeRgbaToPng(Uint8List rgba, int width, int height) async {
  final completer = Completer<ui.Image>();
  ui.decodeImageFromPixels(
    rgba,
    width,
    height,
    ui.PixelFormat.rgba8888,
    completer.complete,
  );
  final image = await completer.future;
  final data = await image.toByteData(format: ui.ImageByteFormat.png);
  if (data == null) throw StateError('PNG 编码失败');
  return Uint8List.sublistView(data);
}

/// 绘制过程中的一帧快照。
class SkinDebugFrame {
  SkinDebugFrame(this.name, this.width, this.height, this.rgba);

  final String name;
  final int width;
  final int height;
  final Uint8List rgba;

  Future<Uint8List> toPng() => encodeRgbaToPng(rgba, width, height);
}

/// 逐层导出开关。
///
/// 为什么需要它：脸上出现一条不该有的像素时（比如「脸中轴一列比相邻列亮一档」），
/// 靠读代码只能一路猜「是哪个 pass 写的」，因为脸有 base → 发冠 → 眼睛 → 眉毛/鼻/
/// 嘴 → 眼型轮廓 → 发型 → 面罩 七个写入阶段，任何一个都可能写进那一格。
/// 打开这个开关后，每个阶段结束都复制一份缓冲区，按顺序导出成 PNG，
/// 那条线第一次出现的那一帧就是元凶，不用再猜。
///
/// 默认关闭：`_snap` 里只有一次 bool 判断，生产路径零开销。
bool debugPasses = false;

/// 最近一次绘制的逐层快照（按写入顺序）。只在 [debugPasses] 为真时累积。
final List<SkinDebugFrame> debugFrames = [];

void _snap(String name, PixelBuffer b) {
  if (!debugPasses) return;
  debugFrames.add(
      SkinDebugFrame(name, b.size, b.height, b.snapshotBytes()));
}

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
        _steps.add(PixelBuffer.darken(base, lv));
      } else if (multiplyUp) {
        // 乘法提亮：保持色相，只把亮度按比例推上去。
        // 深色皮革 / 深棕头发必须走这条：朝白混 34% 就能把 #2E1B0C 洗成
        // #75685F 的灰，帽顶和肩膀直接变成一块灰板。
        _steps.add(PixelBuffer.scale(base, lv));
      } else {
        _steps.add(PixelBuffer.lighten(base, (lv - 1.0) / 1.0));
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

/// 六面朝向的默认光照系数（0..1，越大越亮）。
///
/// 取自 Minecraft 实际渲染的观感：太阳在上方，顶面最亮；
/// 侧面受光最少所以压暗；底面几乎接不到光，最暗。
/// 这组系数决定了同一材质在不同面上的明度差，是「层次分明」的主要来源。
class FaceLight {
  const FaceLight._();

  static const double top = 1.00;
  static const double front = 0.72;
  static const double back = 0.68;
  static const double side = 0.52;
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
  final sculptGain = h <= 2 ? 0.0 : ((h - 2) / 6).clamp(0.0, 1.0) * sculpt;

  for (var row = 0; row < h; row++) {
    final ty = h > 1 ? row / (h - 1) : 0.5;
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
        light = light + (t - 0.5) * gradientAmount;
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
      applyNoise(b, rect[0], rect[1], rect[2], rect[3],
          amount: amount, salt: rect[0] * 7 + rect[1] * 3);
    }
  }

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
  _strokeSeams(b, spans,
      trim: r.color('trim'),
      threshold: 0.34,
      exclude: const [
        [8, 8, 8, 8], // 头部正面
      ]);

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

/// 噪声覆盖率：只有这个比例的 2×2 抖动块真的被抖动，其余保持色阶原色。
///
/// 为什么不是「把 amount 调小」：`applyNoise` 的 amount 控制的是**抖动幅度**，
/// 调小只是把每一块抖得更轻，块仍然块块都在抖——视觉上还是「整片磨砂」，
/// 只是更淡。而真人皮肤的问题是相反方向：**大片平涂 + 少量局部硬细节**。
/// 所以我们保留幅度（保持材质颗粒感），改成只让一部分块抖：其余块回到
/// 色阶的干净原色，整片就从「均匀噪声」变成「成片平涂 + 稀疏颗粒」。
///
/// 0.6 是首版取值（连同一并加的袖口 1px 硬边做小样验证），实测口径见
/// `tools/edge_density_layers.py`；先用 0.6 出 5 张对照，再决定是否回调。
const double kSkinNoiseCoverage = 0.6;

double _noiseCoverage = kSkinNoiseCoverage;

/// 覆盖噪声覆盖率（扫参 / 测试用）；传 null 回到默认。
void setNoiseCoverage(double? v) {
  _noiseCoverage = (v ?? kSkinNoiseCoverage).clamp(0.0, 1.0);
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

/// 全部 72 个 UV 面（内层 36 + 外层 36）的矩形，供整图 pass 遍历。
List<List<int>> _allFaceRects() {
  final out = <List<int>>[];
  for (final block in [kBaseBlocks, kOuterBlocks]) {
    for (final v in block.values) {
      final f = _OuterFaces(v[0], v[1], v[2], v[3], v[4]);
      out.add([f.topX, f.y, f.w, f.d]); // 顶
      out.add([f.topX + f.w, f.y, f.w, f.d]); // 底
      out.add([f.x, f.sideY, f.d, f.h]); // 右
      out.add([f.frontX, f.sideY, f.w, f.h]); // 正
      out.add([f.leftX, f.sideY, f.d, f.h]); // 左
      out.add([f.backX, f.sideY, f.w, f.h]); // 背
    }
  }
  return out;
}

/// 一个面的矩形 + 面内允许的最大色数。
class _FaceSpan {
  const _FaceSpan(this.x, this.y, this.w, this.h, this.limit);

  final int x, y, w, h;

  /// 该面色数上限；0 表示不做限制（结构复杂的面）。
  final int limit;
}

/// 面内限色：把每个面收敛到最多 [limit] 个代表色，超出的像素吸附到最近的
/// 代表色上。
///
/// 为什么需要这一步（这是从同类工具 SkinForge 借来的核心思路）：
///
/// 我们的色阶 + 噪声 + 描边链路会把一张皮肤的色数推到 550–640，而实测一张
/// 好看的参考皮肤只有 56 色——比我们少一个数量级。结论是「好看靠的是克制，
/// 不是精细」。我们此前只能靠手工调配方里的 hex 值（`apply_restrained_palette`）
/// 来控制，但那只管输入，管不了渲染层产出的色数：五阶色阶 × 横向渐变 ×
/// 噪声抖动，每个面自然滚出几十种颜色。
///
/// **关键教训：逐面限色是不够的。** 最初的做法是给 28 个面各自限 4–6 色，
/// 每面确实都收敛了，可全图仍有 128 色——因为 28 个面各自独立挑代表色，
/// 每个面贡献 4–6 个互不相同的颜色，加起来就是上百种。逐面限色管得住
/// 「一个面花了」，管不住「整张皮肤花了」。
///
/// 所以现在分两步：
/// 1. **全局限色**：先按整张皮肤统计频次，挑出总共 [limit] 个代表色；
/// 2. **面内钳制**：再逐面检查，某面超限时把该面内频次最低的颜色吸到
///    该面已有代表色上（防止单个面因为图案/徽记自己滚出二十色）。
///
/// 第 1 步是主力，它才是真正把「56 色 vs 550 色」这个差距关掉的环节。
void _limitColorsPerFace(PixelBuffer b, int limit, SkinRecipe r) {
  // —— 第 1 步：全局限色 ——
  _limitGlobal(b, limit, r);

  // —— 第 2 步：面内钳制 ——
  final faces = _faceSpansFor(limit);
  for (final f in faces) {
    if (f.limit <= 0) continue;
    _limitRect(b, f, r);
  }
}

/// 全局限色：整张皮肤共用一套代表色。
///
/// 为什么这条才是主力：色数膨胀的本质不是「某个面花了」，而是「每个面都
/// 自己有一套近似色」。布料在躯干正面是 #8B3A2E，在袖子上因为噪声偏移成了
/// #8C3B2F、#8A392D……肉眼看是同一个颜色，色数表里却是三个。全局限色把
/// 它们吸到同一个代表色上，色数这才真正降下来。
///
/// 挑代表色的方法是「按频次 + 保证色距」：
/// - 频次高的是主色与它的主要明暗阶（该保留）；
/// - 但只看频次会挑出一堆「同一颜色的微差」，所以每挑一个就检查它与已挑
///   颜色的色距，太近就跳过——这样 [limit] 个名额才花在真正不同的颜色上。
void _limitGlobal(PixelBuffer b, int limit, SkinRecipe r) {
  // —— 名额放宽 ——
  //
  // 配额（配方 colorLimit，默认 22）和色距闸门是两道串联的门，只放一道没用：
  //   * 只放闸门（260 → 130）：频次补满那一步会把候选压回高频色，实测躯干
  //     色数反而从 12.3 掉到 11.2；
  //   * 只放名额（22 → 32）：闸门照样把相邻色阶并掉，实测只从 22 到 24。
  // 所以两个一起放：名额 ×2，闸门 260 → 110。目标是把躯干 11.7 拉到真人 17 附近。
  //
  // 只对 ramp 模式放宽。flat 是「刻意少色」的平涂档（shading != 'ramp'），
  // 名额一起放会把它的色数从 10 抬到 34，等于把 flat 变成「没有色阶的 ramp」，
  // 那两档就没有区别了（skin_shading_ramp_test 的 <20 断言就是守这条）。
  if (r.shading == 'ramp') {
    limit = (limit * 2.0).round();
  }
  // 统计整张皮肤的颜色频次（含叠加层，但排除 detailed 眼睛）。
  //
  // 脸部（8..15 × 8..15）**不参与**这里的统计：它只有 64 个像素，频次永远
  // 排不进前 N 名，于是眉毛/瞳孔/疤痕这些 ±0.15 的微差会被并进某一个代表色，
  // 整张脸糊成「一条浅色竖列 + 一枚十字」。脸单独走下面的局部限色。
  final exempt = _eyeExemptPixels(r, b);
  final faceIdx = <int>{};
  for (var y = 8; y < 16; y++) {
    for (var x = 8; x < 16; x++) {
      faceIdx.add(y * b.size + x);
    }
  }
  final counts = <int, int>{};
  final owned = <int>[];
  for (var y = 0; y < b.height; y++) {
    for (var x = 0; x < b.size; x++) {
      final idx = y * b.size + x;
      if (exempt.contains(idx) || faceIdx.contains(idx)) continue;
      final c = b.get(x, y);
      if (c == null) continue;
      final v = c.toARGB32();
      if (((v >> 24) & 0xFF) < 200) continue;
      counts[v] = (counts[v] ?? 0) + 1;
      owned.add(idx);
    }
  }
  // 色数没超就不动，避免无谓改写。
  if (counts.length <= limit) {
    _limitFace(b, faceIdx);
    return;
  }

  // —— 稳定排序：频次分档降序，同档按 ARGB 升序 ——
  //
  // 原来只按频次排，频次相同/相近时顺序由 Map 的插入顺序（也就是某个颜色
  // 第一次出现的位置）决定。上游任何微小改动（噪声幅度、色阶档数）都会让
  // 两个近似色的频次互有胜负，进而把「谁进代表色、谁被吸走」整组翻掉——
  // 实测这一条会让 0.5%~9% 的像素整块换色，最大通道差 224。表现就是
  // 「改一点东西，某件衣服整体变色」，不可控也不可复现。
  //
  // 两步把它钉住：
  // 1. 频次先量化成档（一档 ≈ 总不透明像素的 1/512），档内用 ARGB 定序，
  //    于是「37 vs 36」这种抖动不会改变顺序，只有真正差一档以上才换位；
  // 2. 收尾再丢掉「选上了但几乎没人用」的代表色（见下方 prune），避免某个
  //    边界代表色把一整片像素拖到一个色相很远的位置上。
  final totalPx = owned.length;
  final step = (totalPx / 512).clamp(1, 1 << 20);
  final reps = counts.entries.toList()
    ..sort((a, b2) {
      final qa = (a.value / step).round();
      final qb = (b2.value / step).round();
      if (qa != qb) return qb.compareTo(qa);
      return a.key.compareTo(b2.key); // 档内定序，跨平台一致
    });

  // 挑代表色：频次降序，但要求与已挑颜色的色距足够远。
  final chosen = <ui.Color>[];
  // 最小色距阈值：明度尺度上约等同于「两阶色阶之间的差」。
  // 太小会把相邻色阶也保留下来（等于没限色），太大会把明暗层次一起削平。
  // 可用 setMinColorDist 注入扫参；默认见 kSkinMinColorDist。
  final minDist = _minColorDist;
  for (final e in reps) {
    if (chosen.length >= limit) break;
    final c = ui.Color(e.key);
    final tooClose =
        chosen.any((k) => _colorDistanceSq(k, c) < minDist);
    if (tooClose) continue;
    chosen.add(c);
  }
  // 色距卡太严导致名额没用满时，按频次补满——总比留下上百种杂色好。
  if (chosen.length < limit) {
    for (final e in reps) {
      if (chosen.length >= limit) break;
      final c = ui.Color(e.key);
      if (chosen.any((k) => k.toARGB32() == c.toARGB32())) continue;
      chosen.add(c);
    }
  }
  if (chosen.isEmpty) return;

  // —— 修剪：把「占不到 0.6% 像素」的代表色撤掉，交给最近的邻居 ——
  //
  // 起因就是上面那段：如果某个代表色是靠频次排序刚好挤进前 limit 名，
  // 它往往只覆盖几十个像素，却把附近一整片「色相接近但明度差一档」的像素
  // 从原来的代表色手里抢走，肉眼就是「这块布换个颜色」。撤掉这种空头代表，
  // 换个稳健的代表色接手，跳变就退化成「相邻色阶微调」。
  final minShare = (totalPx * 0.006).round().clamp(4, 1 << 20);
  var pruned = true;
  while (pruned && chosen.length > 3) {
    pruned = false;
    final tally = List<int>.filled(chosen.length, 0);
    for (final idx in owned) {
      final x = idx % b.size;
      final y = idx ~/ b.size;
      final cur = b.get(x, y);
      if (cur == null) continue;
      var bi = 0;
      var bd = double.infinity;
      for (var i = 0; i < chosen.length; i++) {
        final d = _colorDistanceSq(chosen[i], cur);
        if (d < bd) {
          bd = d;
          bi = i;
        }
      }
      tally[bi]++;
    }
    var worst = -1;
    var worstN = minShare;
    for (var i = 0; i < tally.length; i++) {
      if (tally[i] < worstN) {
        worstN = tally[i];
        worst = i;
      }
    }
    if (worst >= 0) {
      chosen.removeAt(worst);
      pruned = true;
    }
  }

  // 逐像素吸附到最近的代表色。
  for (final idx in owned) {
    final x = idx % b.size;
    final y = idx ~/ b.size;
    final cur = b.get(x, y);
    if (cur == null) continue;
    final cv = cur.toARGB32();
    if (chosen.any((c) => c.toARGB32() == cv)) continue;
    ui.Color? best;
    var bestD = double.infinity;
    for (final c in chosen) {
      final d = _colorDistanceSq(c, cur);
      if (d < bestD) {
        bestD = d;
        best = c;
      }
    }
    if (best != null) b.set(x, y, best);
  }

  // 全局收敛之后再单独收脸：脸用自己的一套代表色，不复用机身色板。
  _limitFace(b, faceIdx);
}

/// 脸部局部限色：脸只有 64 个像素，明度差 0.15 的眉毛/瞳孔/疤痕在全局限色
/// 里活不下来。这里给脸单独一套代表色（上限 [kFacePaletteMax]），色距阈值
/// 比全局细一档——脸内本来就该有更多层次，但仍然会收敛，不会退回几百色。
const int kFacePaletteMax = 16;

void _limitFace(PixelBuffer b, Set<int> faceIdx) {
  final counts = <int, int>{};
  for (final idx in faceIdx) {
    final c = b.get(idx % b.size, idx ~/ b.size);
    if (c == null) continue;
    final v = c.toARGB32();
    if (((v >> 24) & 0xFF) < 200) continue;
    counts[v] = (counts[v] ?? 0) + 1;
  }
  if (counts.length <= kFacePaletteMax) return;

  final reps = counts.entries.toList()
    ..sort((a, b2) {
      if (a.value != b2.value) return b2.value.compareTo(a.value);
      return a.key.compareTo(b2.key);
    });
  // 脸部的色距阈值取全局的四分之一：脸内的层次是「结构」而不是「噪声」。
  final minDist = _minColorDist / 4;
  final chosen = <ui.Color>[];
  for (final e in reps) {
    if (chosen.length >= kFacePaletteMax) break;
    final c = ui.Color(e.key);
    if (chosen.any((k) => _colorDistanceSq(k, c) < minDist)) continue;
    chosen.add(c);
  }
  if (chosen.isEmpty) return;

  for (final idx in faceIdx) {
    final x = idx % b.size;
    final y = idx ~/ b.size;
    final cur = b.get(x, y);
    if (cur == null) continue;
    final cv = cur.toARGB32();
    if (chosen.any((c) => c.toARGB32() == cv)) continue;
    ui.Color? best;
    var bestD = double.infinity;
    for (final c in chosen) {
      final d = _colorDistanceSq(c, cur);
      if (d < bestD) {
        bestD = d;
        best = c;
      }
    }
    if (best != null) b.set(x, y, best);
  }
}

/// detailed 眼睛占据的像素下标集合，限色时豁免。
///
/// 四档明度（上睫毛 / 眼睑高光 / 虹膜 / 下眼睑）是刻意的结构设计，明度差
/// 很小，全局限色会把它压成一两档，眼睛立刻失去神态。这是唯一需要保护的
/// 特例，因为它「看着像噪声、实际上是结构」。
Set<int> _eyeExemptPixels(SkinRecipe r, PixelBuffer b) {
  if (r.head.eyeStyle != 'detailed') return const {};
  final s = <int>{};
  for (var y = 10; y <= 13; y++) {
    for (var x = 9; x <= 14; x++) {
      s.add(y * b.size + x);
    }
  }
  return s;
}

/// 标准人形 UV 的六个面 × 各面允许色数上限。
///
/// 上限按「面的大小」和「该面承载的信息量」分别给：
/// - 8×8 的头正面和 8×12 的躯干正面是视觉焦点，信息多（脸、徽记、腰带），
///   上限给到 [limit]；
/// - 4×12 的四肢面窄，只是布料或皮肤，上限压到 [limit] 的六成——这是色数
///   膨胀最严重的地方（一块 4×12 的布料能滚出 40 多种近似色）；
/// - 头部的顶/背/底四块与躯干侧面同理。
///
/// **叠加层（hat / jacket / sleeve / pants）也在其中，而且是色数膨胀的大头。**
/// 这是实测发现的：只限基础层 28 个面时，每面都已收敛到 4–6 色，全图却仍有
/// 128 色——因为 6 个叠加块 × 6 面 = 36 个面完全没被覆盖。叠加层同样是
/// `fillShaded` + 噪声，色数膨胀机制相同，必须一起限。
///
/// 上限给 [limit] 而不是 limb：叠加层通常只承载一种材质（一件外套、一条裤子），
/// 信息量比基础层少，但它是**整块同色**，一旦限得太狠会把衣摆、袖口的明暗
/// 分界一起抹平，反而更平。所以给满 [limit]。
List<_FaceSpan> _faceSpansFor(int limit) {
  final limb = (limit * 0.6).round().clamp(3, limit);
  final spans = <_FaceSpan>[
    // 头部：正面 / 背面 / 右 / 左（8×8）
    _FaceSpan(8, 8, 8, 8, limit),
    _FaceSpan(24, 8, 8, 8, limit),
    _FaceSpan(0, 8, 8, 8, limb),
    _FaceSpan(16, 8, 8, 8, limb),
    // 头部顶 / 底（8×8，通常只是发顶或肤色，压更狠）
    _FaceSpan(8, 0, 8, 8, limb),
    _FaceSpan(16, 0, 8, 8, limb),
    // 躯干：正面 / 背面（8×12）与两侧（4×12）
    _FaceSpan(20, 20, 8, 12, limit),
    _FaceSpan(32, 20, 8, 12, limit),
    _FaceSpan(16, 20, 4, 12, limb),
    _FaceSpan(28, 20, 4, 12, limb),
    // 躯干顶 / 底（8×4）
    _FaceSpan(20, 16, 8, 4, limb),
    _FaceSpan(28, 16, 8, 4, limb),
    // 右臂：正面 / 背面（4×12）与两侧（4×12）
    _FaceSpan(44, 20, 4, 12, limb),
    _FaceSpan(52, 20, 4, 12, limb),
    _FaceSpan(40, 20, 4, 12, limb),
    _FaceSpan(48, 20, 4, 12, limb),
    // 左臂：正面 / 背面 / 两侧（左臂列布局在 (36,52) 起）
    _FaceSpan(36, 52, 4, 12, limb),
    _FaceSpan(44, 52, 4, 12, limb),
    _FaceSpan(32, 52, 4, 12, limb),
    _FaceSpan(40, 52, 4, 12, limb),
    // 右腿
    _FaceSpan(4, 20, 4, 12, limb),
    _FaceSpan(12, 20, 4, 12, limb),
    _FaceSpan(0, 20, 4, 12, limb),
    _FaceSpan(8, 20, 4, 12, limb),
    // 左腿
    _FaceSpan(20, 52, 4, 12, limb),
    _FaceSpan(28, 52, 4, 12, limb),
    _FaceSpan(16, 52, 4, 12, limb),
    _FaceSpan(24, 52, 4, 12, limb),
  ];

  // 叠加层：按 kOuterBlocks 的块定义推出 6 面矩形，整块 36 面全补上。
  //
  // 叠加层可能在配方里关闭（hat / jacket / sleeves / pants 为 none），那时
  // 这些区域全透明，_limitRect 收集不到像素会直接返回，不会有副作用。
  for (final part in kOuterBlocks.keys) {
    final f = _faces(part);
    spans.addAll([
      _FaceSpan(f.topX, f.y, f.w, f.d, limit), // 顶
      _FaceSpan(f.topX + f.w, f.y, f.w, f.d, limit), // 底
      _FaceSpan(f.x, f.sideY, f.d, f.h, limit), // 右
      _FaceSpan(f.frontX, f.sideY, f.w, f.h, limit), // 正
      _FaceSpan(f.leftX, f.sideY, f.d, f.h, limit), // 左
      _FaceSpan(f.backX, f.sideY, f.w, f.h, limit), // 背
    ]);
  }
  return spans;
}

/// 把一块矩形内的色数收敛到最多 [f.limit] 个。
void _limitRect(PixelBuffer b, _FaceSpan f, SkinRecipe r) {
  // 收集该面所有不透明像素的颜色，统计频次。
  final counts = <int, int>{};
  final pixels = <int>[]; // 压平下标
  for (var y = f.y; y < f.y + f.h; y++) {
    for (var x = f.x; x < f.x + f.w; x++) {
      final c = b.get(x, y);
      if (c == null) continue;
      final v = c.toARGB32();
      if (((v >> 24) & 0xFF) < 200) continue;
      counts[v] = (counts[v] ?? 0) + 1;
      pixels.add(y * b.size + x);
    }
  }
  if (counts.length <= f.limit) return;

  // 挑代表色：按频次降序取前 f.limit 个。
  //
  // 为什么按频次而不是按明度分桶：频次高的通常是主色与它的大面积明暗阶，
  // 正是「该保留下来的层次」；出现一两次的颜色基本是噪声抖动的边角料。
  // 这个方法天然把噪声吸掉、把结构留住，不需要单独识别「哪个是噪声」。
  final reps = counts.entries.toList()
    ..sort((a, b2) => b2.value.compareTo(a.value));
  final chosen = <ui.Color>[];
  for (var i = 0; i < f.limit && i < reps.length; i++) {
    chosen.add(ui.Color(reps[i].key));
  }

  // 眼睛豁免：detailed 眼睛的四档是刻意设计的结构，不能被吸附压平。
  // 判定用「该面内是否存在 detailed 眼睛」——只有头部正面那一块会命中。
  final eyePixels = <int>{};
  if (f.x == 8 && f.y == 8 && r.head.eyeStyle == 'detailed') {
    for (var y = 10; y <= 13; y++) {
      for (var x = 9; x <= 14; x++) {
        eyePixels.add(y * b.size + x);
      }
    }
  }

  // 逐像素吸附到最近的代表色（按 RGB 欧氏距离，权重与 _lumOf 一致地偏向绿）。
  for (final idx in pixels) {
    if (eyePixels.contains(idx)) continue;
    final x = idx % b.size;
    final y = idx ~/ b.size;
    final cur = b.get(x, y);
    if (cur == null) continue;
    final cv = cur.toARGB32();
    // 本来就在代表色集合里，不用动。
    if (chosen.any((c) => c.toARGB32() == cv)) continue;
    ui.Color? best;
    var bestD = double.infinity;
    for (final c in chosen) {
      final d = _colorDistanceSq(c, cur);
      if (d < bestD) {
        bestD = d;
        best = c;
      }
    }
    if (best != null) b.set(x, y, best);
  }
}

/// 两个颜色的加权平方距离（人眼对绿更敏感，权重同 _lumOf）。
double _colorDistanceSq(ui.Color a, ui.Color b) {
  final av = a.toARGB32();
  final bv = b.toARGB32();
  final dr = (((av >> 16) & 0xFF) - ((bv >> 16) & 0xFF)) * 0.299;
  final dg = (((av >> 8) & 0xFF) - ((bv >> 8) & 0xFF)) * 0.587;
  final db = ((av & 0xFF) - (bv & 0xFF)) * 0.114;
  return dr * dr + dg * dg + db * db;
}

/// 眼睛相对脸部要有明度落差，否则远看就是两个看不见的点。
///
/// 抽成独立函数是为了让「描边后重画 detailed 眼睛」也能拿到同一个值——
/// 抽之前它是 _drawHead 的局部变量，重画时只能拿配方原始色，两处不一致。
/// 判定依据必须是脸部的实际像素明度（b 里已经画好的脸），不能用配方色。
ui.Color _adaptiveEyeColor(PixelBuffer b, ui.Color eye, bool rampMode) {
  if (!rampMode) return eye;
  final faceLum = _regionLum(b, 8, 8, 8, 3);
  final eyeLum = _lumOf(eye);
  if (faceLum >= 0 && (eyeLum - faceLum).abs() < 0.12) {
    return faceLum > 0.45
        ? PixelBuffer.darken(eye, 0.55)
        : PixelBuffer.lighten(eye, 0.35);
  }
  return eye;
}

/// 描边之后重画 detailed 眼睛，抹掉描边在眼睛内部留下的黑格。
///
/// 为什么需要这一步：_strokeSeams 按「相邻明度差 > 0.34」描边，而 detailed
/// 眼睛的四档明度（睫毛 / 眼睑高光 / 虹膜 / 瞳孔）每一档都超过阈值，
/// 会被逐格描黑。那些阶梯是眼睛内部结构，不是材质交界。
///
/// 这里用与 _drawEyes 完全相同的绘制序列重画一遍，确保像素一致；
/// 脸底色取自 b 中已画好的区域，眼睛色走 _adaptiveEyeColor 保持同步。
void _repaintDetailedEyesAfterStroke(PixelBuffer b, SkinRecipe r) {
  // 从只认 detailed 扩到全部「有内部结构的眼型」：lidded / upturn / narrow /
  // dot / oval 同样是 1–3 行的阶梯结构，描边 pass 一样会把它们的眼睑明暗差
  // 判成材质交界逐格描黑。之前只有 detailed 在被重画，其余眼型的眼睑线
  // 会随时间被吃掉一半——这也是「换眼型看不出来」的隐藏原因之一。
  const structured = {
    'detailed',
    'lidded',
    'upturn',
    'narrow',
    'dot',
    'oval',
  };
  if (!structured.contains(r.head.eyeStyle)) return;
  if (r.shading != 'ramp') return;
  final eye = _adaptiveEyeColor(b, r.color(r.head.eye) ?? const ui.Color(0xFF141418), true);
  final trim = r.color('trim') ?? const ui.Color(0xFF141418);

  // 异色瞳与瞳孔样式必须原样带上，否则这里会用「单色 + 无瞳孔」重画一遍，
  // 把 `_drawHead` 里刚画好的异色瞳直接抹掉。这个函数是本项目最容易漏改的
  // 地方之一：它是一条「重画序列」，凡是影响眼睛外观的新字段都必须同步到这里。
  final hetL0 = r.color(r.head.eyeColorL);
  final hetR0 = r.color(r.head.eyeColorR);
  ui.Color? hetL, hetR;
  if (hetL0 != null && hetR0 != null && hetL0 != hetR0) {
    hetL = _adaptiveEyeColor(b, hetL0, true);
    hetR = _adaptiveEyeColor(b, hetR0, true);
    if (hetL == hetR) {
      hetL = null;
      hetR = null;
    }
  }
  _drawEyes(b, r.head.eyeStyle, eye, trim,
      pupilStyle: r.head.pupilStyle, eyeL: hetL, eyeR: hetR, seed: _eyeSeed(r));

  // 眼型轮廓同理：它在 `_drawHead` 里画在眉毛之后，这里重画眼睛之后必须
  // 再补一次，否则半个字段都不生效（实测 eyeShape 全部变体最终像素与 auto
  // 完全一致——就是被这个函数抹掉的）。
  _applyEyeShape(b, r, eye, hetL, hetR);
}

/// 在给定的矩形区间 [x, y, w, h] 内描材质交界暗边。
///
/// 判断依据是「左右相邻两个不透明像素的明度差 > [threshold]」，只在交界
/// 右侧那个像素描边——两侧都描会变成 2px 黑边，像素皮肤上显得脏。只做
/// 水平方向检测是有意的：竖向材质交界（腰带、靴口）本身就是横条，水平
/// 检测已能抓到它们的上下边缘，再加竖向检测会让同一条边被描两次。
///
/// 阈值必须按着色模式区分：
/// - flat 模式每个材质只有一个色值，材质之间的差通常 > 0.2，用 0.18 合适；
/// - ramp 模式材质内部本身就横跨 0.62–1.32 五阶，同材质相邻阶的差就能到
///   0.15 以上（尤其带纹样的地方），沿用 0.18 会把大片色阶误判成材质交界，
///   把整块区域描成一片黑——曾经整张「身体正面」被描成纯色 #0a090e。
///   所以 ramp 下阈值抬到 0.34，只抓真正跨材质的强对比（布料 vs 腰带）。
///
/// 采集与写入必须分成两遍扫描：
/// 描边色本身极暗（trim 再压 0.55）。如果边判断边写，刚描过的那个像素就会
/// 成为右侧像素的新「左邻」——它比任何材质都暗，下一列必然再次超过阈值，
/// 黑边于是从左到右连锁扩散，整块区域被刷成纯黑。astro-boy-frame 就是这样
/// 整张脸变成 #0a090e、偏离度掉到 0.02 的（眼睛连同脸部一起被吃掉）。
/// 先收集所有该描的位置、最后统一写入，判断基准就永远是原始像素。
void _strokeSeams(
  PixelBuffer b,
  List<List<int>> spans, {
  ui.Color? trim,
  double threshold = 0.18,
  List<List<int>> exclude = const [],
}) {
  final t = trim ?? const ui.Color(0xFF141418);
  final edge = PixelBuffer.darken(t, 0.55);

  double lum(int rr, int gg, int bb) =>
      (0.299 * rr + 0.587 * gg + 0.114 * bb) / 255;

  final hits = <int>[]; // 压平的像素下标，最后统一写

  bool excluded(int x, int y) {
    for (final r in exclude) {
      if (x >= r[0] && x < r[0] + r[2] && y >= r[1] && y < r[1] + r[3]) {
        return true;
      }
    }
    return false;
  }

  void edgeAt(int x, int y) {
    if (excluded(x, y)) return;
    final cur = b.get(x, y);
    if (cur == null) return;
    final cv = cur.toARGB32();
    if (((cv >> 24) & 0xFF) < 200) return;
    final left = b.get(x - 1, y);
    if (left == null) return;
    final lv = left.toARGB32();
    if (((lv >> 24) & 0xFF) < 200) return;
    final d = (lum((cv >> 16) & 0xFF, (cv >> 8) & 0xFF, cv & 0xFF) -
            lum((lv >> 16) & 0xFF, (lv >> 8) & 0xFF, lv & 0xFF))
        .abs();
    if (d > threshold) hits.add(y * b.size + x);
  }

  for (final s in spans) {
    for (var y = s[1]; y < s[1] + s[3]; y++) {
      for (var x = s[0] + 1; x < s[0] + s[2]; x++) {
        edgeAt(x, y);
      }
    }
  }

  for (final idx in hits) {
    b.set(idx % b.size, idx ~/ b.size, edge);
  }
}

/// 块起点 (x,y) = 右侧面左上角。六面按 T 字排列：
/// 顶(x+d,y) 底(x+d+w,y)（各 w×d），下面一行是右(x,y+d) 正(x+d,y+d)
/// 左(x+d+w,y+d) 背(x+2d+w,y+d)（侧面 d×h，正背 w×h）。
class _OuterFaces {
  const _OuterFaces(this.x, this.y, this.w, this.d, this.h);

  final int x, y, w, d, h;

  int get sideY => y + d;
  int get topX => x + d;
  int get frontX => x + d;
  int get leftX => x + d + w;
  int get backX => x + 2 * d + w;

  /// 六面全部填色。
  void fillAll(PixelBuffer b, ui.Color color) {
    b.fill(topX, y, w, d, color);
    b.fill(topX + w, y, w, d, color);
    b.fill(x, sideY, d, h, color);
    b.fill(frontX, sideY, w, h, color);
    b.fill(leftX, sideY, d, h, color);
    b.fill(backX, sideY, w, h, color);
  }
}

/// 外层块起点：头(32,0) w8 d8 h8；身(16,32) w8 d4 h12；
/// 右臂(40,32) w4 d4 h12；左臂(48,48)；右腿(0,32)；左腿(0,48)。
const Map<String, List<int>> kOuterBlocks = {
  'head': [32, 0, 8, 8, 8],
  'body': [16, 32, 8, 4, 12],
  'rightArm': [40, 32, 4, 4, 12],
  'leftArm': [48, 48, 4, 4, 12],
  'rightLeg': [0, 32, 4, 4, 12],
  'leftLeg': [0, 48, 4, 4, 12],
};

_OuterFaces _faces(String part) {
  final v = kOuterBlocks[part]!;
  return _OuterFaces(v[0], v[1], v[2], v[3], v[4]);
}

/// **内层**（base 层）各部位的块起点，格式与 [kOuterBlocks] 完全一致。
///
/// 有了这张表才能把「内层同一面」逐格搬到外层上——这是 [panel] 造型能保留
/// 配色分区的前提。标准 1.8 布局里 overlay 恰好在 base 的右下侧固定偏移处，
/// 六面尺寸一一对应，所以可以直接按 `_OuterFaces` 同构取坐标。
const Map<String, List<int>> kBaseBlocks = {
  'head': [0, 0, 8, 8, 8],
  'body': [16, 16, 8, 4, 12],
  'rightArm': [40, 16, 4, 4, 12],
  'leftArm': [32, 48, 4, 4, 12],
  'rightLeg': [0, 16, 4, 4, 12],
  'leftLeg': [16, 48, 4, 4, 12],
};

_OuterFaces _baseFaces(String part) {
  final v = kBaseBlocks[part]!;
  return _OuterFaces(v[0], v[1], v[2], v[3], v[4]);
}

/// 装饰档：外层只留「领口 + 下摆」两行（四肢只留下端一行袖口/裤脚）。
///
/// 依据：把 588 张真人皮肤里外层躯干非空的那批裁出来放大，上面是背带、
/// 领口线、腰带点、裙摆边这几样零散件，没有一张是整件衣服——衣服本体全在
/// 内层。外层整件画满时覆盖率 79%，真人是 19%；只留这两行是 25%。
void _fillOuterTrimRows(PixelBuffer b, String part, ui.Color color,
    {bool ramp = false, bool trunkOnly = true}) {
  final f = _faces(part);
  final top = ramp ? ShadeRamp(color).forLight(FaceLight.top) : color;
  final bot = ramp
      ? ShadeRamp(color).forLight(FaceLight.back)
      : PixelBuffer.darken(color, 0.88);
  final faces = <List<int>>[
    [f.frontX, f.sideY, f.w, f.h],
    [f.backX, f.sideY, f.w, f.h],
    [f.x, f.sideY, f.d, f.h],
    [f.leftX, f.sideY, f.d, f.h],
  ];
  // 行数按「躯干 8×12 留 3 行≈25%、四肢 4×12 留 4 行≈33%」定，乘上 45% 的
  // 装饰档占比，躯干落在 11~17%（真人 19）、四肢 15%（真人 18~21%）。
  final topRows = trunkOnly ? 1 : 0;
  final botRows = trunkOnly ? 2 : 5;
  for (final g in faces) {
    for (var i = 0; i < topRows; i++) {
      b.fill(g[0], g[1] + i, g[2], 1, top);
    }
    for (var i = 0; i < botRows; i++) {
      b.fill(g[0], g[1] + g[3] - 1 - i, g[2], 1, bot);
    }
  }
}

/// 画一件外层衣物。
///
/// 历史包袱先讲清楚：最早的版本是 `fillAll` 纯色，外层被涂成一块死板色块，
/// 远景完全看不出「这是一件套在身上的衣服」，只是身体换了颜色。后来加了两阶
/// 明暗（侧面压暗 / 下摆压暗）和 ramp 模式，观感好转但仍有根本问题：
///
/// **外层壳是六面全填的**，而外层壳比内层大 0.5 格。全填时外层把内层完全
/// 包住，那 0.5 格的空隙被填死了——于是「衣服」和「身体」在视觉上粘成一块，
/// 层次感消失。这就是内置皮肤显得「平」的第一主因。
///
/// [RecipeOuter.garmentStyle] 提供四种画法：
///
/// - `panel`（**新默认**）：实心衣面 + 肩线 1 行抬亮 + 下摆 2 行压暗。
///   抓取主流皮肤实测确认：它们的躯干外层是实心面料而非空心框，内层细节
///   直接画在 overlay 上。这是「像一件衣服」而不是「像描边」的关键。
/// - `full`：六面全填，但没有肩线/下摆的三段式，读作一块均匀色板。
/// - `outline`：**只画面边缘一圈**，中间留透明。适合内层已经有胸记/花纹、
///   需要透出来的角色；大面积使用会让躯干变成「口字框」。
/// - `open`：正面大幅留空（只留领口 / 下摆 / 两侧竖条），做出敞怀外套。
/// - `sleeve`：只画袖筒的两端与外侧，中间留空——专门给袖子/裤腿用，
///   因为 4×12 的手臂太窄，`outline` 的环宽会占满整面等于没镂空。
///
/// 另外 [RecipeOuter.hemCut] 控制下摆形状（锯齿 / 开衩 / 斜摆），
/// [RecipeOuter.trimOutline] 控制是否描一圈深色轮廓边，
/// [RecipeOuter.outer.rampSteps] 控制色阶数量（旧版固定 5 阶）。
void _fillGarment(
  PixelBuffer b,
  String part,
  ui.Color color, {
  bool ramp = false,
  double noise = 0,
  String style = 'full',
  String hemCut = 'none',
  bool trimOutline = true,
  int rampSteps = 5,
  double recess = 1.0,
  bool edgeLight = false,
  bool hollowNarrow = false,
}) {
  final f = _faces(part);

  // 色阶：rampSteps 控制阶数（1..6），旧配方默认 5。
  final ShadeRamp shade = _garmentRamp(color, rampSteps, ramp);

  // 短袖/短裤的可见高度。描边、反光、下摆都必须跟着截断，
  // 否则会在下半段空白处画出一圈悬空的边，看起来像浮空的护栏。
  final effH = style == 'short' ? (f.h * 2 ~/ 3).clamp(2, f.h) : f.h;

  // 每面画一层。facing 决定基础明度，gradient 只在够宽的面上开启，
  // 因为 4 像素宽的手臂面做渐变会碎成花斑。
  //
  // 纵向不再走线性 sculpt，改成「分区明暗」：肩部抬亮、腰线压一档、
  // 下摆两行再压一档，其余行保持基础明度。依据是外层试过的两条路
  // 都不行 —— 连续插值（forLight→atLight）把黑外套提成灰、暗像素
  // 30.2%→28.6%（真人 42%）；sculpt 0.40→0.55 出横向暗带像贴胶带。
  // 量化体系下要的是「结构边界」而不是「平滑过渡」，手绘皮肤也是这么画的。
  double bandOffset(int row, int h) {
    if (h < 5) return 0;
    // 躯干顶行是领口，不是肩沿：真人皮肤在领口一律压到接近黑（脖子
    // 与衣服的交界），提亮会读成"白领子"。四肢顶行才是肩沿受光。
    final isBody = part == 'body';
    if (row == 0) return isBody ? -0.12 : 0.07;
    if (row == 1) return isBody ? -0.03 : 0.035;
    final waist = (h * 0.58).round().clamp(2, h - 3);
    if (row == waist) return -0.07;
    if (row >= h - 2) return -0.12;
    return 0;
  }

  void paintFace(int x, int y, int w, int h, double facing) {
    if (ramp) {
      for (var row = 0; row < h; row++) {
        fillShaded(b, x, y + row, w, 1, shade,
            facing + bandOffset(row, h) * recess,
            gradient: w >= 6, gradientAmount: 0.26, sculpt: 0);
      }
    } else {
      b.fill(x, y, w, h, shade.forLight(facing));
    }
  }

  // ---------------------------------------------------------------
  // 各面的绘制区域，由 garmentStyle 决定
  // ---------------------------------------------------------------

  // 中间挖空的「环」：只留边缘 thickness 像素。
  // 用 _applyOutlineRing 而不是直接算矩形，是因为边缘要按面朝向分别着色，
  // 否则环的左右两竖条会和上下两横条一样亮，看起来像贴纸。
  //
  // **面太窄就不挖**：手臂/腿只有 4 像素、躯干侧面也只有 4 像素，环宽 1
  // 挖完只剩中间 2 列。而外层壳比内层大 0.25~0.5 格，那 2 列是悬空在
  // 身体外的，渲染出来就是一根根竖条 —— 整件外套看起来像护栏/脚手架。
  // 4 像素宽的面直接铺满，靠色阶和接缝阴影做层次。
  void paintRingFace(int x, int y, int w, int h, double facing, int thickness) {
    if (ramp) {
      for (var row = 0; row < h; row++) {
        fillShaded(b, x, y + row, w, 1, shade,
            facing + bandOffset(row, h) * recess,
            gradient: w >= 6, gradientAmount: 0.26, sculpt: 0);
      }
    } else {
      b.fill(x, y, w, h, shade.forLight(facing));
    }
    // 太窄（4px 四肢）：默认不挖洞、铺满，避免「护栏式镂空」。
    // 但配方显式指定 armStyle/legStyle 时 hollowNarrow=true，此时把
    // 中间一列挖空——4px 面挖 1 列后左右各留 1 列，正好读成「袖筒/裤管」，
    // 这是显式造型相对 auto 的唯一可见差别，否则 4px 上所有造型长得一样。
    if (w < 6) {
      if (hollowNarrow && w >= 3 && h > 4) {
        _clearRect(b, x + w ~/ 2, y + 1, 1, h - 2);
      }
      return;
    }
    // 挖掉中间，只留 thickness 宽的边
    if (w > thickness * 2 && h > thickness * 2) {
      _clearRect(b, x + thickness, y + thickness,
          w - thickness * 2, h - thickness * 2);
    }
  }

  // 正面：三种风格给不同的镂空方案
  void paintFront() {
    final x = f.frontX, y = f.sideY, w = f.w;
    // 短袖/短裤：只画上面 2/3，下段整段留空露出小臂/小腿。
    // 4px 窄面上挖洞会变成护栏，所以「短」用整段截断而不是镂空。
    final h = style == 'short' ? (f.h * 2 ~/ 3).clamp(2, f.h) : f.h;
    switch (style) {
      case 'outline':
        // 环宽 1：正面只留最外一圈，中间整块透出内层胸口/衣料
        paintRingFace(x, y, w, h, FaceLight.front, 1);
        break;
      case 'open':
        // 4 像素宽的正面（手臂/腿）做不了开襟，只会变成两根竖条。
        if (w < 6) {
          paintFace(x, y, w, h, FaceLight.front);
          break;
        }
        // 开襟外套：领口 2 行 + 下摆 2 行 + 左右各 2 列门襟，中间 4 列镂空。
        //
        // 以前门襟只有 1 列、领口只有 1 行，8×12 的胸口剩下一个 6×9 的大洞，
        // 外套只剩一圈细框 —— 渲染出来是「护栏」而不是「敞怀的外套」。
        // 加厚到 2 列后才有布料的面积感，中间 4 列仍然透出内层。
        paintFace(x, y, w, 2, FaceLight.front);          // 领口
        paintFace(x, y + h - 2, w, 2, FaceLight.front);   // 下摆
        paintFace(x, y, 2, h, FaceLight.front);           // 左襟
        paintFace(x + w - 2, y, 2, h, FaceLight.front);   // 右襟
        break;
      case 'sleeve':
        // 袖筒：肩线 + 袖口 + 两侧；同样，窄面直接铺满。
        if (w < 6) {
          paintFace(x, y, w, h, FaceLight.front);
          break;
        }
        paintFace(x, y, w, 1, FaceLight.front);
        paintFace(x, y + h - 2, w, 2, FaceLight.front);
        paintFace(x, y, 1, h, FaceLight.front);
        paintFace(x + w - 1, y, 1, h, FaceLight.front);
        break;
      case 'panel':
        // 实心衣面（新默认）。与 full 的差别只在「布料的三段式」：
        // 肩部 1 行抬亮、下摆 2 行压暗，中间交给 ramp 渐变。full 是均匀一块，
        // panel 读作「有领口、有垂坠的一件衣服」。
        paintFace(x, y, w, h, FaceLight.front);
        if (ramp && h >= 6 && w >= 3) {
          b.fill(x, y, w, 1, shade.penultimate);
          if (h >= 8) {
            b.fill(x, y + h - 2, w, 2, PixelBuffer.darken(color, 0.72));
          }
        }
        break;
      default: // full
        paintFace(x, y, w, h, FaceLight.front);
    }
  }

  // 背面：比正面收一档。outline/open 风格下背面也镂空，
  // 让「外套」看起来是件有里外的衣物，而不是一块板。
  void paintBack() {
    final x = f.backX, y = f.sideY, w = f.w;
    final h = style == 'short' ? (f.h * 2 ~/ 3).clamp(2, f.h) : f.h;
    if (style == 'outline' || style == 'open' || style == 'sleeve') {
      paintRingFace(x, y, w, h, FaceLight.back, style == 'sleeve' ? 2 : 1);
      // 背面镂空后补一条脊线，避免背面空洞得没有结构
      paintFace(x + w ~/ 2 - (w >= 4 ? 1 : 0), y, w >= 4 ? 1 : w, h,
          FaceLight.back);
    } else {
      paintFace(x, y, w, h, FaceLight.back);
    }
  }

  // 侧面：以前这里「always 整面填」，理由是「挖空会破坏剪影」——
  // 这个判断是错的，而且它正是外层填充率压不下去的主因（实测问题款外层
  // 填充 81~87%，和 96% 的内层几乎一样满，等于没镂空）。
  //
  // 实际上侧面镂空恰恰是**想要的**效果：外层壳比内层大 0.5 格，侧视时透过
  // 镂空能看见内层，这在视觉上读作「袖子笼在手臂外面」，而不是「手臂刷了
  // 一层漆」。剪影由顶面和正面的外缘保证，不会散。
  //
  // 侧面只有 d 像素宽（躯干 4、四肢 4），环宽取 1 才留得下 2×10 的镂空。
  void paintSide(int x, int y, int w, int h) {
    final hh = style == 'short' ? (h * 2 ~/ 3).clamp(2, h) : h;
    if (style == 'full' || style == 'panel' || style == 'short') {
      paintFace(x, y, w, hh, FaceLight.side);
    } else {
      paintRingFace(x, y, w, hh, FaceLight.side, 1);
    }
  }

  // 顶面：整面填。从上往下看时它是肩膀/头顶的轮廓，镂空会让头顶露出
  // 内层头发，看起来像帽子破了个洞。这是唯一「必须实心」的面。
  void paintTop() => paintFace(f.topX, f.y, f.w, f.d, FaceLight.top);

  // 底面：从下往上看几乎看不到，但如果是实心，仰视视角（3D 预览可以拖到
  // 下方）会看到一块突兀的实心板。镂空后反而能让内层透出来，更自然。
  void paintBottom() {
    if (style == 'full' || style == 'panel') {
      paintFace(f.topX + f.w, f.y, f.w, f.d, FaceLight.bottom);
    } else {
      paintRingFace(f.topX + f.w, f.y, f.w, f.d, FaceLight.bottom, 1);
    }
  }

  paintFront();
  paintBack();
  paintSide(f.x, f.sideY, f.d, f.h);
  paintSide(f.leftX, f.sideY, f.d, f.h);
  paintTop();
  paintBottom();

  // ---------------------------------------------------------------
  // 下摆造型：在正面/背面的最下几行做镂空或错位
  // ---------------------------------------------------------------
  if (hemCut != 'none' && style != 'short') {
    _applyHemCut(b, f, hemCut, style);
  }

  // ---------------------------------------------------------------
  // 轮廓描边：内层与外层的交界处压一道暗边
  //
  // 这是「看起来是独立一层」的关键错觉。人眼把深色分界线读作两个物体的
  // 边界，所以哪怕几何上只是一个盒套着另一个盒，描边后也会被理解成
  // 「一件衣服罩在身上」。
  // ---------------------------------------------------------------
  if (trimOutline) {
    // 0.55 偏「深灰」，真人皮肤的层间界线更接近纯黑（压到 0.35~0.45）。
    final edge = PixelBuffer.darken(color, 0.45);
    _outlineOuterFace(b, f.frontX, f.sideY, f.w, effH, edge);
    _outlineOuterFace(b, f.backX, f.sideY, f.w, effH, edge);
  }

  // 边缘反光：沿实际轮廓**内侧**补一道比本体亮一档的 1px 线。
  //
  // 顺序很关键——必须在 trimOutline 之后。深色描边已经把最外一圈压暗，
  // 反光落在它的内侧，两条线合在一起才是「布边翻起来受光」的样子；
  // 反过来先画反光再描边，反光会被深色边整条吃掉。
  //
  // 取 **次亮阶 `penultimate`** 而不是最亮阶：反光只需比本体亮一档。
  // 早先用 `forLight(FaceLight.top)` 会顶到最亮阶，亮色外层料（毛皮、白钢甲）
  // 直接推到纯白被裁掉，形成一条死白硬边——远看像描了个白框，比没有更廉价。
  // 实拍对比里次亮阶的「翻边受光」质感明显更收敛，也保住了材质本身的明暗层次。
  if (edgeLight && ramp) {
    final glow = shade.penultimate;
    _innerRimLight(b, f.frontX, f.sideY, f.w, effH, glow);
    _innerRimLight(b, f.backX, f.sideY, f.w, effH, glow);
    _innerRimLight(b, f.x, f.sideY, f.d, effH, glow);
    _innerRimLight(b, f.leftX, f.sideY, f.d, effH, glow);
  }
}

/// 实心衣面（`panel`）：以**内层同一面的配色分区**为布料底色，再在其上做体积。
///
/// 为什么不复用 [_fillGarment]：它只有单一色相，8×12 的躯干整面铺满后必然把
/// 内层的配色分区抹平。抓取 60 个主流皮肤实测——它们的躯干外层是实心面料，
/// 但 **overlay 色数中位 37**，而我们只有一个自动派生色（实测色数 2~9）。
/// 差的就是「分区」这一层信息，而分区信息全部存在于内层。
///
/// 上一版把继承写在 [_fillGarment] **之后**，肩线、下摆、描边、反光被整面
/// 继承覆写，panel 退化成「内层压暗复制」（实测 overlay/base 亮度比稳定在
/// 0.80~0.90，没有任何梯度）。这一版把顺序反过来：**先继承作底，再叠体积**，
/// 于是同时具备分区与体积，overlay 色数随之上升。
void _fillPanelFromInner(
  PixelBuffer b,
  String part,
  RecipeOuter o, {
  required bool ramp,
}) {
  final f = _faces(part);
  final bf = _baseFaces(part);

  // 布料底色：保留内层 86% 亮度。能读出「这是另一层」，又不至于像深色外套
  // 那样把配色分区吞掉。
  const baseKeep = 0.86;

  /// 逐格把内层同一面的像素搬到外层。
  ///
  /// [faceKeep] 是按面朝向的额外压暗（侧/背/顶比正面暗）；[rowShade] 是按行
  /// 的明暗梯度，用来画肩线与下摆。**只继承不透明的格**：内层该处是空的，
  /// 外层也保持透明，不至于凭空长出一块没有来源的布。
  void copyFace(
    int bx,
    int by,
    int ox,
    int oy,
    int w,
    int h, {
    double faceKeep = 1.0,
    double Function(int row)? rowShade,
  }) {
    for (var j = 0; j < h; j++) {
      final rk = rowShade == null ? 1.0 : rowShade(j);
      for (var i = 0; i < w; i++) {
        final c = b.get(bx + i, by + j);
        if (c == null) continue;
        if (((c.toARGB32() >> 24) & 0xFF) == 0) continue;
        final k = (baseKeep * faceKeep * rk).clamp(0.0, 2.0);
        b.set(ox + i, oy + j, PixelBuffer.scale(c, k));
      }
    }
  }

  // 顶部 1 行抬亮 = 肩线受光；下摆 2 行压暗 = 垂坠阴影。
  // 这两道梯度就是「一件衣服」与「一块色板」的全部区别。
  //
  // 系数要克制：肩线曾经给到 1.20，浅色料（白衬衫、浅灰皮甲）会被推到
  // 208~237 亮度，3D 里读成一条刺眼的死白亮边——和早先 edgeLight 用最亮阶
  // 踩的是同一个坑。1.12 乘上 0.86 的底色系数后约为内层的 0.96，比本体略暗，
  // 只在 ramp 里显得「受光」，不会过曝。下摆 0.76 也避免压成纯黑缺口。
  double frontShade(int row) {
    if (row == 0) return 1.12;
    if (row >= f.h - 2) return 0.76;
    return 1.0;
  }

  final shade = ramp ? frontShade : null;

  copyFace(bf.frontX, bf.sideY, f.frontX, f.sideY, f.w, f.h,
      rowShade: shade);
  copyFace(bf.backX, bf.sideY, f.backX, f.sideY, f.w, f.h,
      faceKeep: 0.96, rowShade: shade);
  // 外层壳比内层宽 0.5 格，侧视是背光面，再压一档。
  copyFace(bf.x, bf.sideY, f.x, f.sideY, f.d, f.h, faceKeep: 0.92);
  copyFace(bf.leftX, bf.sideY, f.leftX, f.sideY, f.d, f.h, faceKeep: 0.92);
  // 顶面是肩膀，继承它才有「衣领压在肩上」的层次；底面几乎看不到，压最暗。
  copyFace(bf.topX, bf.y, f.topX, f.y, f.w, f.d, faceKeep: 0.88);
  copyFace(bf.topX + f.w, bf.y, f.topX + f.w, f.y, f.w, f.d, faceKeep: 0.80);

  if (o.hemCut != 'none') {
    _applyHemCut(b, f, o.hemCut, 'panel');
  }

  // 轮廓描边：深色分界线是「这件衣服独立成层」的核心错觉。继承色本身没有
  // 边界信息，必须补。取该面继承后的一个像素作锚，压暗 45%。
  if (o.trimOutline) {
    final anchor =
        b.get(f.frontX, f.sideY + 1) ?? b.get(f.frontX, f.sideY);
    final edge = PixelBuffer.darken(anchor ?? const ui.Color(0xFF303030), 0.55);
    _outlineOuterFace(b, f.frontX, f.sideY, f.w, f.h, edge);
    _outlineOuterFace(b, f.backX, f.sideY, f.w, f.h, edge);
  }

  // 这里**不做边缘反光**。panel 已经有四层明暗信息：继承色自带的 base
  // ramp 明暗、肩线提亮、下摆压暗、描边。再叠一圈 1px 提亮就是三重叠加——
  // 实测浅色角色（神社巫女的白衣）肩线会被推到 255 纯白，3D 里是一条刺眼的
  // 死白亮边。反光留给 outline/open/sleeve 这些只有单色填充的造型用。
}

/// 外层「用外层色、借内层结构」的填充（参考图模式专用）。
///
/// 与 [_fillPanelFromInner] 的区别只有一个，但很关键：
/// - panel 是**继承内层的颜色**（再压暗 14%）——文字路线里外层与内层本来就是
///   同色系，继承不会串色；
/// - 参考图路线里外层色是图上看来的（红外套 / 银内衬），颜色**必须听配方的**，
///   所以这里只继承内层的**明暗结构**：把内层每个像素相对该面平均亮度的比值，
///   映射成外层色的乘数。内层上的口袋、挎带、胸口分界、褶皱，在外层上就变成
///   同色系的布纹与接缝。
///
/// 为什么非有这一步：lockOuter 打开后外层不再被配额删掉，但 `garmentStyle`
/// 常常是 `full` —— 整面平涂，一件红外套渲染出来就是一块红板子，身上所有
/// 结构全没了。实测奥特曼那张：红外套把胸口的分界、腰带位置一起吃掉，
/// 3D 里读作「穿了一件红背心」。
void _fillOuterTintFromInner(
  PixelBuffer b,
  String part,
  ui.Color color,
  RecipeOuter o, {
  required bool ramp,
}) {
  final f = _faces(part);
  final bf = _baseFaces(part);

  /// 该面内层像素的平均亮度。用它当「本色」，比值才不会因为整面偏亮/偏暗
  /// 而系统性偏色。
  double faceMean(int bx, int by, int w, int h) {
    var sum = 0.0;
    var n = 0;
    for (var j = 0; j < h; j++) {
      for (var i = 0; i < w; i++) {
        final c = b.get(bx + i, by + j);
        if (c == null) continue;
        if (((c.toARGB32() >> 24) & 0xFF) == 0) continue;
        sum += _lumOf(c);
        n++;
      }
    }
    return n == 0 ? 0.5 : sum / n;
  }

  void tintFace(
    int bx,
    int by,
    int ox,
    int oy,
    int w,
    int h, {
    double faceKeep = 1.0,
    double Function(int row)? rowShade,
  }) {
    final mean = faceMean(bx, by, w, h);
    for (var j = 0; j < h; j++) {
      final rk = rowShade == null ? 1.0 : rowShade(j);
      for (var i = 0; i < w; i++) {
        final c = b.get(bx + i, by + j);
        if (c == null) continue;
        if (((c.toARGB32() >> 24) & 0xFF) == 0) continue;
        final ratio = mean <= 0.001 ? 1.0 : _lumOf(c) / mean;
        // 相对明度 0.6~1.5 → 乘数约 0.75~1.17。留出纹理，但不至于把
        // 一件外套画成迷彩：这一档是看着 8 个角色调出来的。
        final m = (0.86 + (ratio - 1.0) * 0.55) * faceKeep * rk;
        b.set(ox + i, oy + j, PixelBuffer.scale(color, m.clamp(0.58, 1.16)));
      }
    }
  }

  // 肩线抬亮、下摆压暗：与 panel 同一套梯度，保证「是件衣服」这个读法一致。
  double frontShade(int row) {
    if (row == 0) return 1.06;
    if (row >= f.h - 2) return 0.82;
    return 1.0;
  }

  final shade = ramp ? frontShade : null;
  tintFace(bf.frontX, bf.sideY, f.frontX, f.sideY, f.w, f.h, rowShade: shade);
  tintFace(bf.backX, bf.sideY, f.backX, f.sideY, f.w, f.h,
      faceKeep: 0.95, rowShade: shade);
  tintFace(bf.x, bf.sideY, f.x, f.sideY, f.d, f.h, faceKeep: 0.90);
  tintFace(bf.leftX, bf.sideY, f.leftX, f.sideY, f.d, f.h, faceKeep: 0.90);
  tintFace(bf.topX, bf.y, f.topX, f.y, f.w, f.d, faceKeep: 0.92);
  tintFace(bf.topX + f.w, bf.y, f.topX + f.w, f.y, f.w, f.d, faceKeep: 0.86);

  if (o.hemCut != 'none') {
    _applyHemCut(b, f, o.hemCut, 'panel');
  }
  if (o.trimOutline) {
    final anchor = b.get(f.frontX, f.sideY + 1) ?? b.get(f.frontX, f.sideY);
    final edge = PixelBuffer.darken(anchor ?? color, 0.55);
    _outlineOuterFace(b, f.frontX, f.sideY, f.w, f.h, edge);
    _outlineOuterFace(b, f.backX, f.sideY, f.w, f.h, edge);
  }
}

/// 给外层衣物的某个面描一圈轮廓。
///
/// 只描**该面内已有不透明像素的最外圈**，不描整面矩形——因为 outline/open
/// 风格下中间是透明的，描矩形边会画出「透明的边框」这种诡异的东西。
/// 该像素是否「画上去了」（不透明）。越界一律当作没画。
///
/// 外层壳的形状是靠 `_clearRect` 挖出来的（兜帽开口、头盔眼窗、开襟镂空），
/// 所以「有没有像素」就是「这个位置属不属于这件衣服」。透明像素必须能被
/// 明确识别出来，否则描边会沿 UV 矩形走而不是沿衣服轮廓走 —— 那正是帽子
/// 看起来像「框了个方盒子」的原因之一。
bool _opaque(PixelBuffer b, int x, int y) {
  final c = b.get(x, y);
  if (c == null) return false;
  return ((c.toARGB32() >> 24) & 0xFF) != 0;
}

void _outlineOuterFace(
    PixelBuffer b, int x, int y, int w, int h, ui.Color edge) {
  for (var row = 0; row < h; row++) {
    for (var col = 0; col < w; col++) {
      final px = x + col, py = y + row;
      if (!_opaque(b, px, py)) continue;
      // 只要四邻里有一个没画（透明或越界），就说明自己在轮廓上
      final isEdge = !_opaque(b, px - 1, py) ||
          !_opaque(b, px + 1, py) ||
          !_opaque(b, px, py - 1) ||
          !_opaque(b, px, py + 1);
      if (isEdge) b.set(px, py, edge);
    }
  }
}

/// 在面的**轮廓内侧**补一道 1px 提亮线（边缘反光）。
///
/// 判据和 [_outlineOuterFace] 必须**互补且独立于已写入的颜色**：
/// 一个像素自己不在轮廓上，但四邻有人在轮廓上，它就是「贴边的那一圈内层」。
/// 这样深色描边在外、亮色反光在内，一圈对一圈，不重不漏。
///
/// **不能靠颜色反推轮廓**：描边已经先把最外一圈改成深色了，如果这里再去
/// 判断「邻格是不是深色边」，只要反光色恰好等于描边色就整个塌掉；而有些
/// 深色料（余烬工匠的 #2E1B0C 皮革）提一档后正好等于描边色 —— 第一版
/// 就是踩了这个坑，反光在深色角色上完全不出。
void _innerRimLight(
    PixelBuffer b, int x, int y, int w, int h, ui.Color glow) {
  // 先算出「谁在轮廓上」，再统一写。不能边判断边写：新写入的亮色会让下一格
  // 判错，反光会一圈一圈往里蔓延，最后整块面都亮一遍。
  final ww = w + 2, hh = h + 2;
  final outline = List<bool>.filled(ww * hh, false);
  bool op(int col, int row) => _opaque(b, x + col, y + row);
  for (var row = 0; row < h; row++) {
    for (var col = 0; col < w; col++) {
      if (!op(col, row)) continue;
      if (!op(col - 1, row) ||
          !op(col + 1, row) ||
          !op(col, row - 1) ||
          !op(col, row + 1)) {
        outline[(row + 1) * ww + (col + 1)] = true;
      }
    }
  }
  bool isOutline(int col, int row) {
    final cx = col + 1, cy = row + 1;
    if (cx < 0 || cy < 0 || cx >= ww || cy >= hh) return false;
    return outline[cy * ww + cx];
  }

  final targets = <int>[];
  for (var row = 0; row < h; row++) {
    for (var col = 0; col < w; col++) {
      if (!op(col, row)) continue;
      if (isOutline(col, row)) continue; // 自己已经是描边，跳过
      final touches = isOutline(col - 1, row) ||
          isOutline(col + 1, row) ||
          isOutline(col, row - 1) ||
          isOutline(col, row + 1);
      if (touches) targets.add((row << 8) | col);
    }
  }
  for (final t in targets) {
    b.set(x + (t & 0xFF), y + (t >> 8), glow);
  }
}

/// 按 [hemCut] 调整下摆形状。
///
/// 只在已经有不透明像素的地方做「删除」，不新增像素——这样无论前面用的是
/// full 还是 outline 风格，镂空结果都不会越界。
void _applyHemCut(
    PixelBuffer b, _OuterFaces f, String hemCut, String style) {
  final faces = <List<int>>[
    [f.frontX, f.sideY, f.w, f.h],
    [f.backX, f.sideY, f.w, f.h],
  ];

  for (final rect in faces) {
    final x = rect[0], y = rect[1], w = rect[2], h = rect[3];
    switch (hemCut) {
      case 'ragged':
        // 锯齿下摆：最下 2 行每隔一列挖掉一格，形成破布感。
        // 用 _clearRect(x,y,1,1) 而不是 b.set(...,null)：PixelBuffer.set
        // 要求非空 Color，镂空必须写全零（等价于 _clearRect 的实现）。
        for (var row = h - 2; row < h; row++) {
          for (var col = 0; col < w; col++) {
            if ((col + row) % 2 == 0) _clearRect(b, x + col, y + row, 1, 1);
          }
        }
        break;
      case 'split':
        // 后开衩：背面正中挖一条竖缝，从下摆往上 4 行
        final cx = f.backX + f.w ~/ 2;
        for (var row = f.h - 4; row < f.h; row++) {
          _clearRect(b, cx, f.sideY + row, 1, 1);
        }
        break;
      case 'asym':
        // 斜下摆：从左到右逐渐多挖一行
        for (var col = 0; col < w; col++) {
          final cut = (col / w * 2).floor();
          for (var k = 0; k < cut; k++) {
            _clearRect(b, x + col, y + h - 1 - k, 1, 1);
          }
        }
        break;
    }
  }
}

/// 构造外层衣物的色阶。
///
/// [steps] 是阶数（1..6）。旧版固定 5 阶已写死在 ShadeRamp 默认值里，
/// 这里显式传入展开的系数，让 6 阶时也能拿到「高光」那一档。
///
/// flat 模式（非 ramp）只需要 2 阶：本色 + 压暗一档，用于侧面对比。
/// 外层色阶倍率（实验开关，默认 1 = 生产行为）。
///
/// 背景：Sobel 统计显示自研皮肤相邻像素灰度差中位 0.39~0.50，真人 0.19，
/// 差 2~2.6 倍。色相族/彩色占比换题材后已经压进真人区间了，剩下的唯一差距
/// 就是「一档跳得太猛」。这个开关把外层 levels 线性插值加密，步长按倍率
/// 摊薄，用来验证「档数不够」到底是不是梯度过硬的原因。
///
/// 只作用于 [_garmentRamp]（外层衣物），内层皮肤、头发、帽子都不动。
int _rampStepMultiplier = 1;

/// 设置外层色阶倍率（仅测试工具调用，生产保持 1）。
void setRampStepMultiplier(int m) => _rampStepMultiplier = m.clamp(1, 3);

/// 面内连续渐变开关（实验旋钮，默认 false = 生产行为）。
///
/// 打开后躯干/手臂/腿的横向取色改走 [ShadeRamp.atLight]（相邻阶线性混合），
/// 不再 `round()` 到整数档。六个面的朝向光系数、部件分区、贴图条款全都不变，
/// 只让「同一面里的 8 列」之间有真正的明暗过渡。
///
/// 依据：Sobel 统计显示自研相邻像素灰度差中位 0.39~0.50、真人 0.19；而把
/// 外层档数 5→9 之后梯度纹丝不动（0.0897→0.0897），说明瓶颈是量化本身，
/// 不是档位数量。
///
/// 已开为生产默认：面内相邻阶线性插值后，>24 硬梯度 22.0%→20.6%、暗像素
/// 29.6%→30.2%（真人均更暗）、平均亮度 91.1→90.0，方向与真人一致；对躯干
/// 内层暴露多的角色（Bike Mechanic / Caldera Watcher 一类）观感提亮明显，
/// 全身覆盖外层的角色几乎无变化，属于低风险净收益。
bool _columnGradient = true;

/// 设置面内连续渐变（仅测试工具调用，生产保持 false）。
void setColumnGradient(bool on) => _columnGradient = on;

/// 面内取色的统一入口：开 [setColumnGradient] 时连续插值，否则量化到档。
ui.Color _shadeAt(ShadeRamp ramp, double l) =>
    _columnGradient ? ramp.atLight(l) : ramp.forLight(l);

/// 把色阶系数列表线性插值加密：[m]=2 时 n 档变 2n-1 档，相邻步长减半。
List<double> _densifyLevels(List<double> lv, int m) {
  if (m <= 1 || lv.length < 2) return lv;
  final out = <double>[];
  for (var i = 0; i < lv.length - 1; i++) {
    final a = lv[i], b = lv[i + 1];
    for (var k = 0; k < m; k++) {
      out.add(a + (b - a) * (k / m));
    }
  }
  out.add(lv.last);
  return out;
}

/// 外层色阶的统一入口：按当前倍率加密后再交给 [ShadeRamp]。
ShadeRamp _mkGarmentRamp(ui.Color base, List<double> levels,
        {bool multiplyUp = false}) =>
    ShadeRamp(base,
        levels: _densifyLevels(levels, _rampStepMultiplier),
        multiplyUp: multiplyUp);

ShadeRamp _garmentRamp(ui.Color base, int steps, bool ramp) {
  if (!ramp) {
    return ShadeRamp(base, levels: const [0.82, 1.00]);
  }
  // 深色布料的上端要收窄，理由同 [_headGearRamp]：默认最亮阶是「朝白 62%」，
  // #5A3A1E 这种深皮革走完是 #C0AAA0 的灰，而顶面（肩膀、帽顶）在俯视角里
  // 占的可见面积很大 —— 深色外套的肩膀会变成一块浅灰板，非常出戏。
  if (_lumOf(base) < 0.28) {
    return _mkGarmentRamp(base, const [0.52, 0.72, 0.86, 1.00, 1.34],
        multiplyUp: true);
  }
  switch (steps.clamp(1, 6)) {
    case 1:
      return _mkGarmentRamp(base, const [1.00]);
    case 2:
      return _mkGarmentRamp(base, const [0.55, 1.00]);
    case 3:
      return _mkGarmentRamp(base, const [0.58, 1.00, 1.48]);
    case 4:
      return _mkGarmentRamp(base, const [0.52, 0.72, 1.10, 1.45]);
    case 6:
      // 六阶：暗部再下探一档，亮部再加一档高光。
      return _mkGarmentRamp(
          base, const [0.46, 0.58, 0.76, 1.00, 1.30, 1.62]);
    default: // 5
      return _mkGarmentRamp(base, const [0.46, 0.70, 1.00, 1.32, 1.62]);
  }
}

/// 内层皮肤（躯干 / 手臂 / 腿）专用色阶。
///
/// **为什么需要它（实测依据，2026-12-10）**：
/// 这三处原本都用 `ShadeRamp(base)` 的默认 5 阶，而默认第 3 阶是 `1.32`，
/// 即「朝白色混合 32%」。`lighten` 是**加性**的 `c + (255-c)*0.32`，
/// 于是相对倍数 = `(0.68L + 81.6) / L ≈ 0.68 + 81.6/L` —— **L 越低倍数越爆炸**：
///
/// | 声明色 | L | 默认倍数 | 本函数倍数 |
/// |---|---|---|---|
/// | `#1A1A22` | 26.6 | 8.66x | 1.69x |
/// | `#3A3230` | 51.6 | 2.27x | 1.00x |
/// | `#2F6B45` | 91.5 | 1.57x | 1.57x |
///
/// 136 个真实内层基色的整组分布也从「中位 1.41x、p90 2.37x、max 8.66x」
/// 收敛到「中位 1.00x、p90 1.00x」。`#3A3230 → #888686` 那种「深棕黑洗成中性灰」
/// 正是 8.66x 分支的结果。
///
/// **为什么不是简单换成 `multiplyUp: true`**：那样全组倍数会被压平到 1.31x，
/// 正好重犯源码里记过的教训——「整组皮肤对比度全偏高、失去个体差异」。
/// 这里改成按主色明度**平滑**收紧上端系数：越暗收得越紧，亮色原样保留，
/// 中间过渡连续，不引入新的分档跳变。
///
/// 注意：只收紧**上端**。下端压暗系数（0.46/0.70）不动，暗部层次不受影响。
///
/// **色阶阶数跟随 `rampSteps`（2026-12-10）**：旧版 `levels` 写死 5 阶，
/// 完全无视配方声明的 `rampSteps`。后果是 `rampSteps=6` 的配方外层走 6 阶
/// （`_garmentRamp` 的 `[0.46,0.58,0.76,1.00,1.30,1.62]`）、内层仍 5 阶，
/// 内外层阶数不一致 → 相邻区块的明度跳变对不齐，内层看起来比外层「平」。
/// 现在按阶梯取下端/中段，再统套 `capLighten`。
///
/// `setLegacyInnerRamp` / `setInnerRampUsesSteps` 是给对照工具用的 A/B 开关，
/// 生产路径恒为新逻辑。
var _legacyInnerRamp = false;

/// 设置内层色阶 A/B 开关（仅测试工具使用，生产不要调用）。
void setLegacyInnerRamp(bool legacy) => _legacyInnerRamp = legacy;

/// 内层色阶是否感知 `rampSteps`（仅测试工具使用）。
/// `false` = 旧的写死 5 阶行为，用于对照量化。
var _innerRampUsesSteps = true;

/// 设置内层色阶是否感知 `rampSteps`（仅测试工具使用，生产不要调用）。
void setInnerRampUsesSteps(bool uses) => _innerRampUsesSteps = uses;

ShadeRamp _innerSkinRamp(ui.Color base, [int rampSteps = 5]) {
  if (_legacyInnerRamp) return ShadeRamp(base);
  // 主色明度越高，「允许朝白走的比例」越大：
  // L=1.00（纯白）时上限 0.55，L=0.10 时上限 0.20。二次曲线让深色段收得更快。
  final lum = _lumOf(base).clamp(0.0, 1.0);
  final capLighten = 0.20 + 0.35 * lum * lum;
  final levels = _innerRampUsesSteps
      ? _innerLevelsForSteps(rampSteps, lum)
      : const [0.46, 0.70, 1.00, 1.32, 1.62];
  final out = <double>[];
  for (final lv in levels) {
    if (lv <= 1.0) {
      out.add(lv);
    } else {
      // 把「朝白比例」夹到上限。系数语义是 `1 + 朝白比例`，所以上限直接加 1。
      final want = (lv - 1.0);
      out.add(1.0 + (want < capLighten ? want : capLighten));
    }
  }
  return ShadeRamp(base, levels: out);
}

/// 内层色阶**阶数注入**（仅量化工具使用，生产恒为 null）。
///
/// 为什么要这个口子：[_innerLevelsForSteps] 对 1~5 阶一律返回固定的 5 阶色阶
/// （那是有实测依据的决策，别改）。于是「配方写 rampSteps=1」根本测不出内层
/// 降阶的效果——上一轮把 100 张的 rampSteps 改成 1，内层密度纹丝不动
/// （0.917→0.913），被误读成「内层密度与色阶无关」，其实是开关没接上。
///
/// 接上之后才能把内层 0.887 这块拆开：色阶占多少、噪声占多少、其余占多少。
/// 只用于 `tools/render_builtin_recipes.dart` 的扫参，默认 null 表示不干预。
int? _innerRampStepsOverride;

/// 设置内层色阶阶数注入（仅测试工具使用，生产不要调用）。
void setInnerRampStepsOverride(int? steps) => _innerRampStepsOverride = steps;

/// 内层「分列明暗偏移」的缩放（仅量化工具使用，生产恒为 1.0）。
///
/// 内层躯干正面是按列分区的圆柱受光：最外两列压 0.18、次外两列压 0.06/0.10，
/// 于是 8 列里有 4 列和前后的明度不同 —— 每个面内部自己就带 3~4 条竖边。
/// 这是"立体感"的来源，也是内层边缘密度结构底线的最大嫌疑。
///
/// 缩放到 0 就是"平面色块"（真人的常见做法），放大到 1 是现状。
/// 只用来量化这一项占多少，不参与生产。
double _innerSideBias = 1.0;

/// 设置内层分列明暗偏移的缩放（仅测试工具使用，生产不要调用）。
void setInnerSideBias(double s) => _innerSideBias = s;

/// 把内层分列偏移按当前缩放写回（0 = 平面，1 = 现状）。
double _bias(double v) => v * _innerSideBias;

/// 按阶数展开一组系数，语义与 [_garmentRamp] 的分档表一致。
List<double> _innerLevelsFor(int steps) => switch (steps) {
      1 => const [1.00],
      2 => const [0.55, 1.00],
      3 => const [0.58, 1.00, 1.48],
      4 => const [0.52, 0.72, 1.10, 1.45],
      6 => const [0.46, 0.58, 0.76, 1.00, 1.30, 1.62],
      _ => const [0.46, 0.70, 1.00, 1.32, 1.62],
    };

/// 内层色阶按阶数展开。
///
/// ## 不是「照抄 [_garmentRamp] 的分档」
///
/// 一开始的想法是让内层跟着 `rampSteps` 走 1..6 阶，与 `_garmentRamp` 完全对齐。
/// **实测否决了「一刀切」（2026-12-10，196 个配方）**：
///
/// | rampSteps | 配方数 | 内层层次 | 外层层次 | 改善/退化 |
/// |---|---|---|---|---|
/// | 4 | 57 | 0.2703→0.2868 (+1.6pp) | 0.2430→0.2541 | ↑29/↓19/=9 |
/// | 5 | 88 | 不变 | 不变 | =88 |
/// | 6 | 51 | 0.2673→0.2728 (+0.5pp) | 0.2921→0.2895 | ↑23/↓20/=8 |
///
/// 4 阶那栏看着漂亮，但**是假的**。真正的原因在 `forLight`：
/// 它把明度线性映射到 `0..n-1` 的档号，而内层扫过的明度范围很窄——
///
/// | 部位 | 明度范围 | 5 阶覆盖 | 4 阶覆盖 | 6 阶覆盖 |
/// |---|---|---|---|---|
/// | 躯干正面 | ≈0.36~0.92 | 3 档 | 3 档 | 4 档 |
/// | 肢体(4px) | `facing±0.10` | 2 档 | 2 档 | 2 档 |
///
/// 也就是说 4 阶**并没有多出任何一档**，`↑29/↓19` 全部来自档位边界挪动
/// —— 这是纯噪音，不是层次增加。6 阶才是真把躯干从 3 档推到 4 档，
/// 但它的 ↑23/↓20 又接近抛硬币（改善与退化几乎相抵）。
///
/// ## 历史策略（已被下面 2026-12-12 的 2 阶结论取代，保留作记录）
///
/// 旧策略是「只对 6 阶生效，其余一律维持 5 阶」：6 阶躯干多一档、
/// 并把最亮阶从 1.62 收到 1.52 抵消 panel 的亮阶叠加；1~5 阶维持 5 阶。
/// 那套是按「层次」优化的，没有考虑边缘密度；现在按密度归因改成固定 2 阶。
///
/// 内层色阶默认阶数（2026-12-12 由 5 改为 2）。
///
/// 依据是内层边缘密度的逐项归因（100 张，`tools/edge_density_layers.py` 同口径）：
/// 内层 0.887，真人 583 张是 0.642，而内层密度里**色阶是唯一可调的大头**
/// （1 阶 0.800 / 2 阶 0.850 / 3 阶 0.880 / 4 阶 0.873 / 5 阶 0.887）。
///
/// 为什么落在 2 而不是 1：1 阶内层会塌成一张纯色纸（已用 3 列对照确认）。
/// 为什么不是 3 或 4：非单调（3 阶比 4 阶还密），是 `forLight` 档位边界挪动
/// 产生的噪音，不可用作旋钮。
///
/// 2 阶的连带效果（同批实测）：合起来 0.809→0.788、亮度 126.4→121.6、
/// 暗像素 18.7%→20.8%，三项都朝真人（0.626 / 104.4 / 42.0%）方向走。
const int kSkinInnerRampSteps = 2;

List<double> _innerLevelsForSteps(int steps, double lum) {
  if (_innerRampStepsOverride != null) {
    return _innerLevelsFor(_innerRampStepsOverride!);
  }
  // 内层阶数不再跟随配方的 `rampSteps`：那是外层"这件衣服有多少明暗"的
  // 语义，内层跟着走只会把密度推高，而且 3/4/6 阶都测不出单调收益。
  return _innerLevelsFor(kSkinInnerRampSteps);
}

/// 头部配件（帽子 / 头发）专用色阶。
///
/// 为什么不直接用 [_garmentRamp]：5 阶默认色阶的最亮阶是「朝白色走 62%」。
/// 对 #2E1B0C 这种深棕皮革，走完是 #AFA8A3 —— 一块灰白；而帽子的顶面在
/// 45° 视角下占了整颗头近三分之一的可见面积，于是帽子看起来像扣了个白铁皮盖。
///
/// 暗色主色把上端收到 lighten 0.34（#6E5546），既保留了「上面受光」的
/// 结构，又不至于把色相洗掉。亮色主色仍走原来的色阶：白色系会自动转入
/// 「只压暗」分支，不会往更白的方向溢出。
ShadeRamp _headGearRamp(ui.Color base, int steps) {
  if (_lumOf(base) < 0.22) {
    return ShadeRamp(base,
        levels: const [0.52, 0.72, 0.86, 1.00, 1.34], multiplyUp: true);
  }
  return _garmentRamp(base, steps, true);
}

/// 外层「默认全开」时，`auto` 部位的取色来源。
///
/// 规则是「跟内层同材质」，这样自动补出来的壳与身体同色系，只靠明暗和轮廓
/// 分隔，不会凭空给角色加一身没描述过的颜色：
/// - 帽子 `auto` → 头发：palette.hair → 眉毛色 → 头部主色压暗。
/// - 夹克 / 袖 / 裤 `auto` → 对应部位的内层主色（body.base / arms.base /
///   legs.base），再交给 `_fillGarment` 走色阶 + 描边做厚度。
///
/// 取不到色时返回 null，该部位就不画（例如配方连内层主色都没有的脏数据）。
ui.Color? _autoHairColor(SkinRecipe r) {
  final hair = r.color('hair');
  if (hair != null) return hair;
  final brow = r.color(r.head.brow);
  if (brow != null) return brow;
  final headBase = r.color(r.head.base);
  if (headBase != null) return PixelBuffer.darken(headBase, 0.42);
  return null;
}

/// 外层 `auto` 衣物色的派生：把内层色按明度错开一档，让外层与内层分开。
///
/// 旧版直接取内层同色，导致外层只是内层上面一层「同色描边」，特征读不出来。
/// 但绝不能换成新色相——那会给「一身墨绿」的角色凭空添一身红。这里只在
/// **同一色相**上调明度：亮内层压暗一档（像罩了件深色外衣），暗内层提亮
/// 一档（避免外层糊成一团黑）。色相、饱和度都不动，只是明度错开，
/// 于是 outline 镂空透出的内层与外圈之间出现清晰但不刺眼的明度接缝。
/// 自动外层色的取法：围绕内层色做同色相、错开明度的派生。
///
/// 只改明度、不注入新色相——单色角色（全身一个颜色的盔甲、紧身衣）
/// 如果被凭空加上红/金/蓝，比同色系更难解释。
///
/// 试过改成「优先取调色板里的强调色」（外部 85% 的外层与内层不同色），
/// 但在自动配方体系里结果是每个角色躯干糊成一块 accent 色，比同色派生更差。
/// 外部之所以能换色，是人工给 overlay 配了完整配色，不是随手挑一个强调色。
ui.Color _deriveAutoGarment(ui.Color inner) {
  return _lumOf(inner) >= 0.5
      ? PixelBuffer.scale(inner, 0.82)
      : PixelBuffer.scale(inner, 1.22);
}

/// 画外层配件。没有配件时一个像素都不写，外层保持全透明（露出内层）。
///
/// [lockOuter] 为 true 时**三处随机配额全部让位**：外层覆盖率配额（55% 直接
/// 不画外层）、露肤配额（30% 全包 / 22% 短袖短裤）、免帽子配额（25% 不外画
/// 头发）。含义是「配方说要穿什么就穿什么」。
///
/// 为什么需要这个开关：这三条配额按角色名哈希分档，是为了把整体分布掰向真人
/// （真人只有 19% 穿外层），代价是**配方里的外层颜色有 42% 根本不生效**
/// （248 张内置配方实测：改 jacket 只有 105 张出现像素变化）。文字路线看不出来
/// ——模型本来就在猜；但参考图路线不行：用户传了张红蓝配色的角色，模型照实
/// 报了 `outer.jacket=red`，被配额整片删掉，渲染出来是一只灰的，图就白传了。
void _drawOuter(PixelBuffer b, SkinRecipe r,
    {int limbRampCap = kSkinLimbRampCap,
    String outerDrop = '',
    bool lockOuter = false}) {
  final o = r.outer;
  // —— 外层覆盖率配额（v14）——
  //
  // 按 UV 逐区统计覆盖率，这是"我们像剪纸、真人像玩具"最直接的一条：
  //
  //   区域        我们    真人 588 张
  //   躯干外层    79%     19%
  //   手臂外层    79%     18%
  //   腿外层      79%     21%
  //   头外层      57%     31%
  //
  // 真人约八成角色根本不穿外层——64×64 双层皮肤的第二层在他们手里是
  // "可选装饰"（帽檐、袖口、裤脚留几格），在我们这里是"人人一件外套"。
  // 这多出来的一圈直接把模型撑大，还把内层的高光全盖住（腿区亮度我们
  // 0.25 / 真人 0.39），细节也只能堆在外层上（手臂碎度我们 28% / 真人 7%）。
  //
  // 配额按角色名哈希分档，不改配方、不重跑模型。
  //
  // 分档比例是反推出来的：真人躯干 19%、四肢 18~21%，三个区几乎一致，
  // 说明他们的分布是**二选一**——要么整件外套，要么一件都没有，几乎没有
  // 「只留躯干不留袖子」这类中间态。所以这里也只做两档，任何中间档都会把
  // 躯干覆盖率顶回 30% 以上。
  //   76%  只有内层 + 帽子（外层躯干/四肢全不画）→ 躯干 0 / 四肢 0
  //   24%  维持现状                             → 躯干 79 / 四肢 79
  // 加权后 19 / 19，与真人一致。没有真实角色名的调用（测试、最小配方）
  // 保持原样，不参与配额。
  // 参考图模式（lockOuter）下不参与：外层颜色是用户给的事实，不能被配额删掉。
  final outerCovSel = (lockOuter || r.name == kDefaultSkinName)
      ? -1
      : _coverHash('${r.name}#outer') % 100;
  var effDrop = outerDrop;
  // 两档：55% 无外层 / 45% 装饰档（躯干只留领口+下摆两行、四肢只留袖口一行）。
  //   躯干外层 = 0.45×25% ≈ 11~17%（真人 19%）
  //   四肢外层 = 0.45×17% ≈ 8%（真人 18~21%）
  // 原来还有一档「22% 保持整件」，实测躯干 33% 高于真人 19%，所以要压下来的
  // 正是这一档，不是装饰档本身。
  var decorOuter = false;
  if (effDrop.isEmpty && outerCovSel >= 0) {
    if (outerCovSel < 55) {
      effDrop = 'limbsBody';
    } else {
      decorOuter = true;
    }
  }
  final dropBody = effDrop == 'limbsBody';
  final dropLimbs = effDrop == 'limbs' || dropBody;
  // 外层衣物同样要跟着配方的着色模式走：ramp 配方下用色阶，
  // 否则外层会以纯色盖住内层，整块正面变成死平板。
  final rampMode = r.shading == 'ramp';

  // —— 外层默认全开（v10）——
  //
  // 旧默认全是 `none`，模型拿不准就全填 `none`，生成出来的皮肤只有内层，
  // 而内层是贴着身体的，没有 0.5 格外壳，所以永远是「一颗光方块」。
  // 现在没写的部位一律按 `auto` 补，只有明确写 `none` 才不画。
  final autoHat = o.hat == 'auto';
  final autoGarment = o.jacket == 'auto' ||
      o.sleeves == 'auto' ||
      o.pants == 'auto';
  // auto 部位与内层不同色。默认走 **panel（继承式实心衣面）**。
  //
  // 这里踩过两次坑，记清楚免得再走回头路：
  //
  // 1) 第一版 auto 走 outline：只画一圈边、中间透出内层。抓取 60 个主流皮肤
  //    实测后确认那是错的——它们的躯干外层是实心面料，逐像素覆盖率中间也有
  //    42~58%，内层细节直接画在 overlay 上。outline 的结果是「口字框」。
  // 2) 第二版 auto 走 panel 的「单色铺满」：overlay 只有一个派生色，8×12 的
  //    整面铺满必然吞掉内层分区——白衬衫变深蓝、红白分层糊成一片红，两轮
  //    3D 对比都证明更差，于是又退回 outline。
  //
  // 现在这一版把「继承」放在最前：先用内层同一面的像素（压暗 14%）作布料
  // 底色，再把肩线、下摆、描边、反光画在它之上。实测 7 个角色：全身 overlay
  // 色数 11.3 → 15.0，躯干肩线/下摆亮度差 3.6~88 → 87~146，配色分区与图案
  // 全部保留，3D 下每行都比旧版饱满。所以 auto 重新指向 panel。
  //
  // full 只在部位被显式写成具体颜色（autoGarment 为 false）时才是旧行为。
  // —— 露肤配额：把分布掰成真人那样的两极 ——
  //
  // 抓 203 张手绘皮肤：躯干「完全包住」50.5%、「露超 35%」14.5%，中间那档
  // 反而少；手臂全包 54.2%、腿全包 71.0%。我们是人人露一点（躯干裸露中位
  // 0.120、全包只有 32.4%，腿全包 42.4%），所以 250 条看着像同一批人。
  //
  // 按角色名哈希分配：30% 全包（敞怀的也收成实心）、10% 彻底短袖短裤、
  // 其余照配方。配额定在渲染层而不是改写 all250.json，是因为重跑配方要
  // 40 分钟，而这里改完重渲染 5 分钟就能看到新分布。
  // 没有真实角色名的调用（测试、最小配方）用默认名，不参与配额分配。
  final covSel = (lockOuter || r.name == kDefaultSkinName)
      ? -1
      : _coverHash(r.name) % 100;
  // 比例照校准后的真人分布定（用每张脸自己的肤色当参考，不再靠固定阈值，
  // 否则米色/棕褐衣服会被误判成皮肤，把真实覆盖率算成 34%）：
  //
  //   部位   真人全包   真人露>35%   我们（30/10 版）
  //   躯干    61.2%       7.9%        56.0% / 3.2%
  //   手臂    62.6%      11.7%        78.2% / 4.4%
  //   腿      72.9%       7.0%        90.7% / 3.2%
  //
  // 也就是说我们不是露多了，是**包太严**——手臂比真人多包 16 个点、腿多包
  // 18 个点，「露超过三成」的角色只有真人的一半不到。所以全包档压回 30%，
  // 短袖档从 10% 提到 22%，正好把多包的那十来个点还回去。
  final coverAll = covSel >= 0 && covSel < 30;
  final bareLimbs = covSel >= 30 && covSel < 52;

  var garmentStyle = o.garmentStyle == 'auto'
      ? (autoGarment ? 'panel' : 'full')
      : o.garmentStyle;
  if (coverAll && (garmentStyle == 'open' || garmentStyle == 'sleeve')) {
    // 收到 panel 而不是 full：full 是六面全填纯色，会把胸前的挎带、口袋、
    // 分区全部吞成一块（试过，crimson-castle-heir 的黑带直接没了）；
    // panel 继承 base 那一面的像素，闭合的同时图案全留。
    garmentStyle = 'panel';
  }
  // 装饰档：外层不画整件，只留一圈轮廓（＝领口 + 两襟 + 下摆）。
  //
  // 依据是真人躯干外层的实际形状——把 588 张里外层非空的裁出来看，那上面
  // 是背带、领口线、腰带点、裙摆边这几样零散件，没有一张是整件衣服；
  // 衣服本体全画在内层。我们反过来了：内层一套、外层又套一件，等于穿两件。
  // outline 在 8×12 的躯干上正好是那一圈，落在内层同一件衣服上就是「有边」。
  if (decorOuter && garmentStyle != 'full') {
    garmentStyle = 'outline';
  }

  // —— 帽子 / 头发 ——
  final hat = autoHat ? _autoHairColor(r) : r.color(o.hat);
  // 25% 角色不外画帽子/头发，直接露出内层那块短发（真人有相当一部分是这样：
  // 外层头覆盖只有 31%，而「顶+背」两面就占 33%，说明不少角色的头外层是空的）。
  // 这条同时把 headO 从 55% 往 31% 压，是 3D 里最显眼的「脑袋大一圈」。
  // lockOuter 时不参与：参考图里看到的头发/头盔得照画。
  final noHatOuter = !lockOuter &&
      r.name.isNotEmpty &&
      r.name != kDefaultSkinName &&
      _coverHash('${r.name}#noHat') % 100 < 25;
  if (hat != null && o.hat != 'none' && !noHatOuter) {
    final f = _faces('head');
    final trim = r.color(o.hatTrim);
    // auto 帽子的本体是头发；写死了颜色但没写造型时保持旧的 helmet 行为。
    final style = o.hatStyle == 'auto' ? (autoHat ? 'hair' : 'helmet') : o.hatStyle;

    if (style == 'hair') {
      // 头发：顶/底/背全铺，两侧各 2 列，正面只留 1 行发际线。
      //
      // 刘海行数是被眉毛位置倒逼出来的：外层贴图在预览与游戏里都比内层大一圈
      // （预览按 6:5 放大，实际模型约 3%），所以外层 2 行会吃掉内层 2.4 行——
      // 正好把第 10 行的眉毛削掉一半，脸又变成两个眼点。1 行只盖到内层 1.2 行，
      // 眉毛完整露出，脸才立得住。
      // 顶面留最前一排不铺：3D 下头顶前缘会露出 1 像素内层发色，
      // 读作「头发与自己发际的分层」，而不是一整个扣死在头上的帽壳。
      // 抓取的主流皮肤里，头发顶面前缘普遍不是整块齐平（正面第一行覆盖
      // 只有 30~62%），这条留白让剪影更像头发而不是头盔。
      b.fill(f.topX, f.y + 1, f.w, f.d - 1, hat);
      b.fill(f.topX + f.w, f.y, f.w, f.d, hat);
      b.fill(f.backX, f.sideY, f.w, f.h, hat);
      // 两侧：60% 整面，40% 只留前 2 列 + 后 2 列。减下来的部分靠内层侧面
      // 自带的那块发面接住，不会露皮肤。
      final hairSideFull = _coverHash('${r.name}#hairSide') % 100 < 60;
      if (hairSideFull) {
        b.fill(f.x, f.sideY, f.d, f.h, hat);
        b.fill(f.leftX, f.sideY, f.d, f.h, hat);
      } else {
        b.fill(f.x, f.sideY, 2, f.h, hat);
        b.fill(f.x + f.d - 2, f.sideY, 2, f.h, hat);
        b.fill(f.leftX, f.sideY, 2, f.h, hat);
        b.fill(f.leftX + f.d - 2, f.sideY, 2, f.h, hat);
      }
      b.fill(f.frontX, f.sideY, f.w, 1, hat);
      // 刘海下缘补两缕垂到第二行，破掉「一条笔直横线」的机械感。
      // 只取 2 列：整排 2 行会把内层眉毛削掉一半（旧版本踩过这个坑）。
      for (final c in const [2, 5]) {
        b.set(f.frontX + c, f.sideY + 1, hat);
      }
    } else if (style == 'cap') {
      // 鸭舌帽：顶面 + 两侧/背面各上 4 行 + 正面上 2 行 + 帽檐。
      b.fill(f.topX, f.y, f.w, f.d, hat);
      // 同上：两侧要铺满整条侧脸（d 列），原来的 2 列只盖住前半张侧脸。
      b.fill(f.x, f.sideY, f.d, 4, hat);
      b.fill(f.leftX, f.sideY, f.d, 4, hat);
      b.fill(f.backX, f.sideY, f.w, 4, hat);
      b.fill(f.frontX, f.sideY, f.w, 2, hat);
      if (trim != null) b.fill(f.frontX, f.sideY + 2, f.w, 1, trim);
    } else if (style == 'hood') {
      // 兜帽：这是「alpha 镂空」最典型的用法，专门用来打破方块感。
      //
      // 做法：顶部与后脑整面铺满，正面挖一个**上宽下窄的不规则开口**，
      // 只露出一部分脸（而不是像 helmet 那样规整地挖两个眼洞）。
      // 镂空形状是硬编码的三段宽度，但因为是 8×8 的小面，这个手调形状
      // 反而比程序化生成更像「布料自然的开口」。
      //
      // 开口形状（正面 8 列 × 8 行，行下标 0 是头顶）：
      //   行 0-1：不挖（帽檐压在额头上）
      //   行 2-3：挖中间 6 列（额头露出）
      //   行 4-5：挖中间 6 列（眼睛露出）
      //   行 6  ：挖中间 4 列（鼻/嘴上部）
      //   行 7  ：挖中间 2 列（下巴一点点，其余仍是布料 → 兜帽的兜口感）
      const openings = <int>[0, 0, 6, 6, 6, 6, 4, 2];
      b.fill(f.topX, f.y, f.w, f.d, hat);          // 头顶整铺
      b.fill(f.topX + f.w, f.y, f.w, f.d, hat);    // 底
      b.fill(f.backX, f.sideY, f.w, f.h, hat);     // 后脑整铺
      b.fill(f.x, f.sideY, f.d, f.h, hat);         // 右侧整铺
      b.fill(f.leftX, f.sideY, f.d, f.h, hat);     // 左侧整铺
      for (var row = 0; row < 8; row++) {
        final keep = openings[row];
        final pad = (8 - keep) ~/ 2;
        if (keep > 0) {
          b.fill(f.frontX + pad, f.sideY + row, keep, 1, hat);
        }
      }
      // 帽沿压一道暗边，让兜帽有厚度
      if (trim != null) b.fill(f.frontX, f.sideY, f.w, 1, trim);
    } else {
      // helmet（默认）：六面全铺，正面挖出眼睛窗口让内层眼睛可见。
      f.fillAll(b, hat);
      _clearRect(b, f.frontX + 1, f.sideY + 3, 2, 2);
      _clearRect(b, f.frontX + 5, f.sideY + 3, 2, 2);
      if (trim != null) b.fill(f.frontX, f.sideY + 7, f.w, 1, trim);
    }

    // —— 着色：六面都上，且只作用于「已经画上去的像素」——
    //
    // 旧版只重刷顶面与后脑/两侧，正面为了保住镂空形状完全不参与着色，
    // 于是帽子正面永远是一块纯色（`b.fill` 的结果）。在 3D 里，一块没有
    // 明暗变化、没有织纹的平面方块，无论颜色多准都只会读成「塑料盒子」。
    if (rampMode) {
      final ramp = _headGearRamp(hat, o.rampSteps);
      final last = ramp.length - 1;
      // 头发比布料碎，织纹给强一档（单位是色阶档数）
      final strand = style == 'hair' ? 0.45 : 0.30;
      // 六面各占一档：顶最亮 → 正 → 侧/背 → 底。用下标而不是百分比，
      // 深色帽子和浅色帽子都不会被推到「朝白 62%」那一档上去。
      final topStep = last;
      final frontStep = last - 1;
      final sideStep = last - 2;
      // 凹凸强度：同一套下标，放大「上亮下暗 + 褶皱」的幅度。
      final rc = o.recess;

      _resculptExisting(b, f.topX, f.y, f.w, f.d, ramp, topStep,
          sculpt: 0.8 * rc, strand: strand * 0.5, gradient: 0.5, keep: trim);
      _resculptExisting(b, f.topX + f.w, f.y, f.w, f.d, ramp, 1,
          sculpt: 0.6 * rc, strand: strand * 0.5, keep: trim);
      _resculptExisting(b, f.x, f.sideY, f.d, f.h, ramp, sideStep,
          sculpt: 1.0 * rc, strand: strand * rc, keep: trim);
      _resculptExisting(b, f.frontX, f.sideY, f.w, f.h, ramp, frontStep,
          sculpt: 1.0 * rc, strand: strand * rc, gradient: 0.4, keep: trim);
      _resculptExisting(b, f.leftX, f.sideY, f.d, f.h, ramp, sideStep,
          sculpt: 1.0 * rc, strand: strand * rc, keep: trim);
      _resculptExisting(b, f.backX, f.sideY, f.w, f.h, ramp, sideStep,
          sculpt: 1.0 * rc, strand: strand * rc, gradient: 0.4, keep: trim);

      // 下缘压一档：帽檐压在额头、兜帽口压在脸颊，这条缝是「帽子有厚度」
      // 最关键的暗示。手绘皮肤几乎都会画这一道。
      final seam = PixelBuffer.darken(hat, 0.55);
      _shadowLowerEdge(b, f.x, f.sideY, f.d, f.h, seam);
      _shadowLowerEdge(b, f.frontX, f.sideY, f.w, f.h, seam);
      _shadowLowerEdge(b, f.leftX, f.sideY, f.d, f.h, seam);
      _shadowLowerEdge(b, f.backX, f.sideY, f.w, f.h, seam);
    }
    if (o.trimOutline) {
      final edge = PixelBuffer.darken(hat, 0.58);
      // 只描「真正露在轮廓上的边」：六个面都过一遍，透明处自动跳过，
      // 所以镂空形状（眼窗/兜帽开口）也会有一圈暗边，形状才立得住。
      _outlineOuterFace(b, f.topX, f.y, f.w, f.d, edge);
      _outlineOuterFace(b, f.topX + f.w, f.y, f.w, f.d, edge);
      _outlineOuterFace(b, f.x, f.sideY, f.d, f.h, edge);
      _outlineOuterFace(b, f.frontX, f.sideY, f.w, f.h, edge);
      _outlineOuterFace(b, f.leftX, f.sideY, f.d, f.h, edge);
      _outlineOuterFace(b, f.backX, f.sideY, f.w, f.h, edge);
    }
    // 帽子的边缘反光。只做正面与两侧：顶面在 3D 里本来就最亮，再补一圈
    // 反光会读成「帽顶开了个白洞」。
    if (o.edgeLight && rampMode) {
      final gearRamp = _headGearRamp(hat, o.rampSteps);
      final glow = gearRamp.step(gearRamp.length - 1);
      _innerRimLight(b, f.frontX, f.sideY, f.w, f.h, glow);
      _innerRimLight(b, f.x, f.sideY, f.d, f.h, glow);
      _innerRimLight(b, f.leftX, f.sideY, f.d, f.h, glow);
    }
  }

  // —— 夹克（身体外层）——
  //
  // 躯干 8×12 够宽，outline/open 的镂空环能站得住，所以直接用配方给的
  // garmentStyle（默认 full 保持旧外观）。
  // auto 衣物色不再照抄内层同色——那会让外层只是内层的一圈同色描边，
  // 特征读不出来。改为从内层色派生一个同色相、错开明度的变体。
  final jacketInner = r.color(r.body.base);
  final jacket = o.jacket == 'auto'
      ? (jacketInner == null ? null : _deriveAutoGarment(jacketInner))
      : r.color(o.jacket);
  if (jacket != null && o.jacket != 'none' && !dropBody) {
    if (decorOuter) {
      _fillOuterTrimRows(b, 'body', jacket, ramp: rampMode, trunkOnly: true);
    } else if (garmentStyle == 'panel') {
      // panel 走「继承内层分区的实心衣面」，见 [_fillPanelFromInner]。
      // 不能再先调 _fillGarment：那会先铺一层单色再被继承整面覆写，
      // 肩线/下摆/描边/反光全部作废（上一版就是这个缺陷，实测 overlay/base
      // 亮度比稳定 0.80~0.90 且没有任何梯度），而且白白画一遍。
      //
      // 参考图模式下改成「用外层色、借内层结构」：panel 会连**颜色**一起
      // 继承，红外套会被染回内层的银色（实测奥特曼），所以必须换实现。
      if (lockOuter) {
        _fillOuterTintFromInner(b, 'body', jacket, o, ramp: rampMode);
      } else {
        _fillPanelFromInner(b, 'body', o, ramp: rampMode);
      }
    } else if (lockOuter && garmentStyle == 'full') {
      // full 是整面平涂，参考图路线里等于把胸口结构全部抹掉。锁外层时
      // 换成「外层色 + 内层结构」，一件红外套才有领口、下摆、口袋的位置感。
      _fillOuterTintFromInner(b, 'body', jacket, o, ramp: rampMode);
    } else {
      _fillGarment(b, 'body', jacket,
          ramp: rampMode,
          noise: r.noise,
          style: garmentStyle,
          hemCut: o.hemCut,
          trimOutline: o.trimOutline,
          rampSteps: o.rampSteps,
          recess: o.recess,
          edgeLight: o.edgeLight);
    }
  }

  // —— 袖子（双臂外层）与裤腿（双腿外层）——
  //
  // 手臂/腿只有 4 像素宽。若把配方的 outline 直接套上去，环宽 1 会吃掉
  // 左右两列，中间只剩 2 列 —— 镂空效果几乎看不出来，还白白丢了 50% 的
  // 布料面积。所以这里改用 sleeve 风格：留肩线 + 袖口 + 两侧，中间留空，
  // 视觉上是「袖筒」而不是「袖子上刷了漆」。
  //
  // 但如果配方本身写的是 full，就尊重配方（有些设计就是紧身长袖）。
  // 造型来源：配方显式指定 armStyle/legStyle 就用它，否则跟随 garmentStyle。
  // garmentStyle 的 auto 已改走 panel，四肢因此拿到「实心长袖/裤筒」，
  // 不再是旧默认的 only-cuff（全身只剩末端 2px 袖口）。
  // 想要短袖/短裤时由配方写 armStyle/legStyle = "short"。
  final explicitArm = o.armStyle != 'auto';
  final explicitLeg = o.legStyle != 'auto';
  String armWanted = explicitArm ? o.armStyle : garmentStyle;
  String legWanted = explicitLeg ? o.legStyle : garmentStyle;
  // 露肤配额直接覆盖配方的 armStyle/legStyle。
  //
  // 为什么不让位给配方：all250 里 armStyle 显式写 full 的有 182 条、legStyle
  // 193 条，让位等于这条配额只对 60 来张生效，分布根本掰不动（第一版实测
  // 248 张只变了 56 张）。配方里原本的 short/sleeve 是被分配而不是被设计，
  // 覆盖掉不丢信息。
  if (coverAll) {
    armWanted = 'full';
    legWanted = 'full';
  } else if (bareLimbs) {
    armWanted = 'short';
    legWanted = 'short';
  }
  // 装饰档的四肢：只留末端一道袖口/裤脚，跟真人外层里那几格同义。
  if (decorOuter) {
    armWanted = 'short';
    legWanted = 'short';
  }
  String limbStyle(String want) {
    if (want == 'full' ||
        want == 'outline' ||
        want == 'open' ||
        want == 'short') {
      return want;
    }
    // panel / auto 都落到 sleeve：四肢只有 4px 宽，单色实心会把整条手臂
    // 糊成一根同色柱子，3D 下角色会失去「手臂 vs 躯干」的层次。
    // 袖筒（肩线+袖口+两侧）既有覆盖又留出内层，才是这里的正确形态。
    return 'sleeve';
  }
  // 显式造型才允许 4px 面镂空（auto 保持旧的铺满外观）；配额档一律实心。
  final armHollow =
      explicitArm && armWanted != 'full' && !coverAll && !bareLimbs;
  final legHollow =
      explicitLeg && legWanted != 'full' && !coverAll && !bareLimbs;

  final sleevesInner = r.color(r.arms.base);
  final sleeves = o.sleeves == 'auto'
      ? (sleevesInner == null ? null : _deriveAutoGarment(sleevesInner))
      : r.color(o.sleeves);
  // 四肢只有 4 列宽，色阶要封顶（见 kSkinLimbRampCap 的注释）。
  final limbSteps = o.rampSteps > limbRampCap ? limbRampCap : o.rampSteps;
  if (decorOuter) {
    // 装饰档：四肢只留袖口/裤脚一行，衣长不再盖满整条手臂。
    if (sleeves != null && o.sleeves != 'none' && !dropLimbs) {
      for (final key in ['rightArm', 'leftArm']) {
        _fillOuterTrimRows(b, key, sleeves, ramp: rampMode, trunkOnly: false);
      }
    }
  } else if (sleeves != null && o.sleeves != 'none' && !dropLimbs) {
    final armStyleFinal = limbStyle(armWanted);
    for (final key in ['rightArm', 'leftArm']) {
      // 参考图模式 + 实心长袖：4px 宽的整面平涂会把手臂糊成一根同色柱子，
      // 连肘部的明暗都没了。这里同样换成「外层色 + 内层结构」。
      if (lockOuter && armStyleFinal == 'full') {
        _fillOuterTintFromInner(b, key, sleeves, o, ramp: rampMode);
        continue;
      }
      _fillGarment(b, key, sleeves,
          ramp: rampMode,
          noise: r.noise,
          style: armStyleFinal,
          hemCut: o.hemCut,
          trimOutline: o.trimOutline,
          rampSteps: limbSteps,
          recess: o.recess,
          edgeLight: o.edgeLight,
          hollowNarrow: armHollow);
    }
  }
  final pantsInner = r.color(r.legs.base);
  final pants = o.pants == 'auto'
      ? (pantsInner == null ? null : _deriveAutoGarment(pantsInner))
      : r.color(o.pants);
  if (decorOuter) {
    if (pants != null && o.pants != 'none' && !dropLimbs) {
      for (final key in ['rightLeg', 'leftLeg']) {
        _fillOuterTrimRows(b, key, pants, ramp: rampMode, trunkOnly: false);
      }
    }
  } else if (pants != null && o.pants != 'none' && !dropLimbs) {
    final legStyleFinal = limbStyle(legWanted);
    for (final key in ['rightLeg', 'leftLeg']) {
      if (lockOuter && legStyleFinal == 'full') {
        _fillOuterTintFromInner(b, key, pants, o, ramp: rampMode);
        continue;
      }
      _fillGarment(b, key, pants,
          ramp: rampMode,
          noise: r.noise,
          style: legStyleFinal,
          hemCut: o.hemCut,
          trimOutline: o.trimOutline,
          rampSteps: limbSteps,
          recess: o.recess,
          edgeLight: o.edgeLight,
          hollowNarrow: legHollow);
    }
  }

  // —— 短袖/短裤档：把 base 四肢上被收短后露出来的那一段改成肤色 ——
  //
  // 只把第二层收短是不够的：露出来的是 base 层的颜色，而 base 四肢通常画
  // 的是袖色/裤色而不是皮肤（body.base 是衣服色）。实测 8 个角色出 3D，
  // 短袖的样子全读成「手臂从肘部断掉、剩一根深色细条」。
  //
  // 肤色取 head.base（头部底色基本就是这张图的肤色），并把上下两段各压
  // 一档明度，避免露出一整块死平的面。
  if (bareLimbs) {
    // 用 rawColor：露出来的是皮肤，不该跟着衣服一起被压深/提亮，否则深色档
    // 角色的手臂会变成深褐色、亮色档的会变成惨白。
    final skinRaw = r.rawColor(r.head.base);
    if (skinRaw != null) {
      // 肤色封顶：配方里有相当比例的角色肤色接近纯白（机器人/幽灵/白化设定），
      // 直接露出来在 3D 里读成「穿了条白裤子」，比不露还怪。压到 0.86 为止。
      final skinTone = _lumOf(skinRaw) > 0.86
          ? PixelBuffer.darken(skinRaw, 0.86)
          : skinRaw;
      final skinDark = PixelBuffer.darken(skinTone, 0.88);
      for (final key in const ['rightArm', 'leftArm', 'rightLeg', 'leftLeg']) {
        final g = _baseFaces(key);
        final cut = g.h * 2 ~/ 3;
        final rest = g.h - cut;
        if (rest <= 0) continue;
        void paint(int x, int y, int w) {
          b.fill(x, y, w, rest, skinTone);
          b.fill(x, y + rest - 1, w, 1, skinDark);
        }

        paint(g.frontX, g.sideY + cut, g.w);
        paint(g.backX, g.sideY + cut, g.w);
        paint(g.x, g.sideY + cut, g.d);
        paint(g.leftX, g.sideY + cut, g.d);
      }
    }
  }

  // —— 眼镜（头部外层，只画镜框，镜片留空露出内层眼睛）——
  final glasses = r.color(o.glasses);
  if (glasses != null && o.glasses != 'none') {
    final f = _faces('head');
    final style = o.glassesStyle;
    if (style == 'visor') {
      // 护目镜：正面一条 8×3 横带，中间两行挖空露出眼睛。
      b.fill(f.frontX, f.sideY + 2, f.w, 3, glasses);
      _clearRect(b, f.frontX + 1, f.sideY + 3, 2, 1);
      _clearRect(b, f.frontX + 5, f.sideY + 3, 2, 1);
      b.fill(f.x, f.sideY + 3, f.d, 1, glasses);
      b.fill(f.leftX, f.sideY + 3, f.d, 1, glasses);
    } else {
      // round/square：双眼各一个 3×3 镜框，中心 1×1 挖空露出内层眼睛。
      for (final ex in [1, 5]) {
        final gx = f.frontX + ex - 1;
        final gy = f.sideY + 3;
        b.fill(gx, gy, 3, 1, glasses); // 上沿
        b.fill(gx, gy + 2, 3, 1, glasses); // 下沿
        b.set(gx, gy + 1, glasses);
        b.set(gx + 2, gy + 1, glasses);
        if (style == 'square') {
          // 方框：上下沿补满，中心 1×1 挖空。
          _clearRect(b, gx + 1, gy + 1, 1, 1);
        }
      }
      b.fill(f.frontX + 3, f.sideY + 4, 2, 1, glasses); // 鼻梁
      b.fill(f.x, f.sideY + 4, f.d, 1, glasses); // 镜腿
      b.fill(f.leftX, f.sideY + 4, f.d, 1, glasses);
    }
  }

  // —— 袖口（双臂外层末端一圈）——
  //
  // `cuffStyle` 必须是三态：band / frill / none。旧版只特判 `frill`，
  // 于是 `none` 和 `band` 走同一条实心带分支 —— 短袖配方即使写了
  // `cuffStyle:'none'` 也会在裸露的小臂末端画一圈 2px 袖口，看起来像
  // 「袖口悬空套在皮肤上」。这里按样式分流。
  final cuffs = r.color(o.cuffs);
  final cuffStyle = o.cuffStyle;
  // `armWanted == 'short'` 时袖子的填充只到 2/3 高处，袖口却按整面取末端
  // 两行 —— 那两行落在裸露的小臂上，画出来就是「悬空袖口」。模型侧已经
  // 由 normalizeRenderFields 把短袖的 cuffStyle 推成 none，这里再兜一层，
  // 让编辑器里手动改成短袖的配方也一样干净。
  if (cuffs != null &&
      o.cuffs != 'none' &&
      cuffStyle != 'none' &&
      armWanted != 'short') {
    for (final key in ['rightArm', 'leftArm']) {
      final f = _faces(key);
      if (cuffStyle == 'frill') {
        // 褶边袖口：末端两行做亮暗交替的细褶，比实带更像布。
        final shade = PixelBuffer.darken(cuffs, 0.68);
        for (var row = 0; row < 2; row++) {
          for (var col = f.frontX; col < f.frontX + f.w; col++) {
            final c = (col - f.frontX + row) % 2 == 0 ? cuffs : shade;
            b.set(col, f.sideY + f.h - 2 + row, c);
          }
        }
      } else {
        b.fill(f.frontX, f.sideY + f.h - 2, f.w, 2, cuffs);
        // 袖口上缘 1px 硬高光：真人皮肤在袖口/衣摆这类「布与布交界」处
        // 习惯压一道高对比的 1px 亮线，而不是靠色阶慢慢过渡。内层降到 2 阶
        // 之后过渡更少，这条亮线正好补回「局部硬细节」，且只占 1 行像素，
        // 不会把色数推高（仍是 cuffs 的一个提亮档）。
        final hi = PixelBuffer.lighten(cuffs, 0.11);
        b.fill(f.frontX, f.sideY + f.h - 2, f.w, 1, hi);
        b.fill(f.backX, f.sideY + f.h - 2, f.w, 1, hi);
      }
      b.fill(f.backX, f.sideY + f.h - 2, f.w, 2, cuffs);
      b.fill(f.x, f.sideY + f.h - 2, f.d, 2, cuffs);
      b.fill(f.leftX, f.sideY + f.h - 2, f.d, 2, cuffs);
    }
  }

  // —— 局部部件层（肩甲/斜挎带/腰带/腰扣/翻领/胸徽）——
  // 画在所有衣物之后，因此无论 garmentStyle 怎么镂空，部件都完整可见。
  _drawOuterParts(b, r, rampMode);
}

/// 画外层的局部辨识部件：肩甲、斜挎带、腰带、腰扣、翻领、胸徽。
///
/// 这是外层「加法」的核心。旧版外层只有挖空和打光，任何角色看起来都是
/// 一块带明暗的矩形壳；能让人一眼认出的肩甲/腰带/胸徽此前都画在内层，
/// 被外层一盖就没了。这里把它们提到外层之上，全部默认 'none'（老配方
/// 外观不变），由配方按角色描述自由开启、自由配色——没有任何硬编码的
/// 角色锚点，"孙悟空必有金箍"这类映射一概不存在。
void _drawOuterParts(PixelBuffer b, SkinRecipe r, bool rampMode) {
  final o = r.outer;

  // —— 肩甲：左右臂顶端一块覆盖。用内层手臂色派生明度，可显式配色。——
  final shoulder = r.color(o.shoulder);
  if (shoulder != null && o.shoulder != 'none') {
    final hi = rampMode ? PixelBuffer.scale(shoulder, 1.10) : shoulder;
    final lo = rampMode ? PixelBuffer.darken(shoulder, 0.74) : shoulder;
    for (final key in ['rightArm', 'leftArm']) {
      final f = _faces(key);
      // 顶面整铺，正面/背面/两侧各覆盖上 3 行，读起来像扣在肩上的甲片。
      b.fill(f.topX, f.y, f.w, f.d, hi);
      b.fill(f.frontX, f.sideY, f.w, 3, shoulder);
      b.fill(f.backX, f.sideY, f.w, 3, lo);
      b.fill(f.x, f.sideY, f.d, 3, shoulder);
      b.fill(f.leftX, f.sideY, f.d, 3, shoulder);
      // 甲片下缘压一道暗边，做出厚度。
      b.fill(f.frontX, f.sideY + 3, f.w, 1, lo);
    }
  }

  final bodyF = _faces('body');

  // —— 斜挎带：从右肩到左腰的一条斜线，只画正面与背面。——
  final sash = r.color(o.sash);
  if (sash != null && o.sash != 'none') {
    final lo = rampMode ? PixelBuffer.darken(sash, 0.72) : sash;
    for (var row = 0; row < bodyF.h; row++) {
      // 斜线：列随行线性下降，2 像素宽才在 8 列正面立得住。
      final col = bodyF.w - 1 - (row * (bodyF.w - 1) ~/ (bodyF.h - 1));
      b.set(bodyF.frontX + col, bodyF.sideY + row, sash);
      if (col + 1 < bodyF.w) {
        b.set(bodyF.frontX + col + 1, bodyF.sideY + row, lo);
      }
      // 背面镜像一条，转过去也能看到。
      final bc = row * (bodyF.w - 1) ~/ (bodyF.h - 1);
      b.set(bodyF.backX + bc, bodyF.sideY + row, sash);
    }
  }

  // —— 腰带：躯干腰部一圈（正面/背面整条 + 两侧）——
  final belt = r.color(o.belt);
  if (belt != null && o.belt != 'none') {
    final by = bodyF.sideY + bodyF.h - 4;
    final lo = rampMode ? PixelBuffer.darken(belt, 0.70) : belt;
    b.fill(bodyF.frontX, by, bodyF.w, 2, belt);
    b.fill(bodyF.backX, by, bodyF.w, 2, lo);
    b.fill(bodyF.x, by, bodyF.d, 2, belt);
    b.fill(bodyF.leftX, by, bodyF.d, 2, belt);

    // —— 腰扣：腰带正中 2×2 的亮块 + 一圈暗边。——
    final buckle = r.color(o.buckle);
    if (buckle != null && o.buckle != 'none') {
      final bx = bodyF.frontX + (bodyF.w - 2) ~/ 2;
      b.fill(bx, by - 1, 2, 4, PixelBuffer.darken(buckle, 0.55));
      b.fill(bx, by, 2, 2, buckle);
    }
  }

  // —— 翻领：领口两侧各一片 V 形，比 body.chest 更上层。——
  final collar = r.color(o.collar);
  if (collar != null && o.collar != 'none') {
    final lo = rampMode ? PixelBuffer.darken(collar, 0.78) : collar;
    // 正面：左片从 (0,0) 斜向中心，右片镜像，形成 V 领。
    for (var i = 0; i < 3; i++) {
      b.set(bodyF.frontX + i, bodyF.sideY + i, collar);
      b.set(bodyF.frontX + bodyF.w - 1 - i, bodyF.sideY + i, collar);
      b.set(bodyF.frontX + i + 1, bodyF.sideY + i, lo);
      b.set(bodyF.frontX + bodyF.w - 2 - i, bodyF.sideY + i, lo);
    }
    // 背面：整条立领。
    b.fill(bodyF.backX, bodyF.sideY, bodyF.w, 1, collar);
  }

  // —— 胸徽：胸口正中 2×2 的小徽记。——
  final emblem = r.color(o.chestEmblem);
  if (emblem != null && o.chestEmblem != 'none') {
    final ex = bodyF.frontX + (bodyF.w - 2) ~/ 2;
    final ey = bodyF.sideY + 3;
    final edge = PixelBuffer.darken(emblem, 0.55);
    b.fill(ex - 1, ey - 1, 4, 4, edge);
    b.fill(ex, ey, 2, 2, emblem);
  }
}

/// 按配方绘制一张 64×32 披风 PNG（Java 版披风纹理）。
///
/// 披风模型 10×16×1，纹理只用到左上角 22×17 区域：
/// outside (1,1) 10×16（别人从背后看到的外面）、inside (12,1) 10×16、
/// top (1,0) 10×1、bottom (11,0) 10×1、左右各 1×16 边条。
/// 其余像素保持全透明——这是原版披风模板的实际布局。
///
/// 注意：outside 是 x=1..10，不是 x=12..21。早期版本把徽记画到了 inside
/// 面，导致别人看到的披风只有一片纯色，看起来像「披风没生效」。
Future<Uint8List> paintCape(SkinRecipe r) async {
  final c = r.cape;
  final b = PixelBuffer(64, 32);
  final base = r.color(c.base) ?? const ui.Color(0xFFC4182C);
  final trim = r.color(c.trim) ?? const ui.Color(0xFF141418);
  final emblem = r.color(c.emblem);

  // 披风与皮肤主体共用同一套着色规则：ramp 配方走色阶 + 朝向 + 噪声，
  // flat 配方保持历史纯色输出。此前披风一直只看 2–3 种颜色（主色 + 边条），
  // 在游戏里就是一块死平的布——色阶改造时漏掉了这条路径。
  final rampMode = r.shading == 'ramp';
  final ramp = ShadeRamp(base);

  /// 填一块披风面：outside 面朝后（背对玩家视线最外层），
  /// inside 面朝前，边条按侧面处理。
  void capeFill(int x, int y, int w, int h, double facing) {
    if (rampMode) {
      fillShaded(b, x, y, w, h, ramp, facing,
          gradient: w >= 6, gradientAmount: 0.24);
    } else {
      b.fill(x, y, w, h, base);
    }
  }

  // 两个大面（outside 外面 + inside 内面）都填主色。
  // 玩家从背后看到的是 outside 面，给它背向光；inside 面贴身体一侧稍亮。
  capeFill(1, 1, 10, 16, FaceLight.back);
  capeFill(12, 1, 10, 16, FaceLight.side);

  // 四条边条：top(1,0) / bottom(11,0) / left(0,1) / right(11,1)。
  // 边条用 trim 色，同样走色阶以便和主色一起呈现体积感。
  final trimRamp = ShadeRamp(trim);
  void trimFill(int x, int y, int w, int h, double facing) {
    if (rampMode) {
      fillShaded(b, x, y, w, h, trimRamp, facing);
    } else {
      b.fill(x, y, w, h, trim);
    }
  }

  trimFill(1, 0, 10, 1, FaceLight.top);
  trimFill(11, 0, 10, 1, FaceLight.top);
  trimFill(0, 1, 1, 16, FaceLight.side);
  trimFill(11, 1, 1, 16, FaceLight.side);

  // 图案只画在 outside 面（x 1..10），这面才是别人看到的。
  if (c.style == 'border' || c.style == 'emblem') {
    for (var i = 0; i < 10; i++) {
      b.set(1 + i, 1, rampMode ? trimRamp.forLight(FaceLight.top) : trim);
      b.set(1 + i, 16, rampMode ? trimRamp.forLight(FaceLight.bottom) : trim);
    }
  }
  if (c.style == 'emblem' && emblem != null) {
    // 居中 7 行菱形徽记：outside 面 x=1..10 的中心列是 5。
    // 早期只有 5 行，在 10×16 的披风面上偏小，游戏里几乎看不出图案；
    // 放大到 7 行（宽 7 像素、高 7 行）后辨识度明显提升，且仍完整落在
    // outside 面内（x=2..8 / y=5..11），不会越界到 inside。
    const halfWidths = [0, 1, 2, 3, 2, 1, 0];
    for (var row = 0; row < halfWidths.length; row++) {
      final half = halfWidths[row];
      // ramp 模式下徽记按行微调明度：上半偏亮、下半偏暗，
      // 否则一块纯色菱形贴在有色阶的布上会显得像贴纸。
      final rowColor = rampMode
          ? PixelBuffer.lighten(emblem, 0.18 - row * 0.06)
          : emblem;
      for (var col = -half; col <= half; col++) {
        b.set(5 + col, 5 + row, rowColor);
      }
    }
  }

  if (rampMode) {
    // 噪声：只作用于两面大布，幅度比其他材质低（布面本身就该有细微纹理）。
    applyNoise(b, 1, 1, 10, 16, amount: r.noise * 0.8, salt: 4101);
    applyNoise(b, 12, 1, 10, 16, amount: r.noise * 0.8, salt: 4102);
    // 材质交界描边：布面与边条之间明度差通常已超阈值，会自动描一道暗边，
    // 让披风边缘在游戏里不至于糊成一片。
    _strokeSeams(b, const [
      [1, 0, 10, 1],
      [11, 0, 10, 1],
      [0, 1, 1, 16],
      [11, 1, 1, 16],
      [1, 1, 10, 16],
      [12, 1, 10, 16],
    ], trim: trim, threshold: 0.34);
  }

  return b.toPng();
}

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
void applyNoise(
  PixelBuffer b,
  int x,
  int y,
  int w,
  int h, {
  double amount = 0.07,
  int salt = 0,
}) {
  if (amount <= 0) return;
  for (var row = 0; row < h; row++) {
    for (var col = 0; col < w; col++) {
      final px = x + col, py = y + row;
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
      final n = _coordHash(px ~/ 2, py ~/ 2, salt);
      // 覆盖率：块级抽稀（见 kSkinNoiseCoverage）。用另一套 salt 单独掷骰，
      // 保证「抖哪些块」与「抖多少」互不相关，否则会退化成有规律的图案。
      // 抽样用与 2×2 分块相同的坐标，四像素共命运，不会出现半块抖半块不抖。
      if (_coordHash(px ~/ 2, py ~/ 2, salt + 977) > _noiseCoverage) continue;
      // 映射到 [-1, 1]，多数坐标落在 0 附近，形成自然抖动而非均匀噪点。
      final delta = (n - 0.5) * 2 * amount;
      b.set(px, py,
          delta >= 0 ? PixelBuffer.lighten(cur, delta) : PixelBuffer.darken(cur, 1 + delta));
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

/// 头部 8×8×8：top(8,0) bottom(16,0) right(0,8) front(8,8) left(16,8) back(24,8)
void _drawHead(
  PixelBuffer b,
  SkinRecipe r,
  ui.Color base,
  ui.Color dark,
  ui.Color light,
  ui.Color trim,
) {
  final crest = r.color(r.head.crest);
  final gem = r.color(r.head.foreheadGem);
  final eye = r.color(r.head.eye) ?? const ui.Color(0xFFF5D547);
  final jaw = r.color(r.head.jaw) ?? dark;
  final rampMode = r.shading == 'ramp';
  final headRamp = ShadeRamp(base);

  /// 填一块面：ramp 模式按面朝向导光，flat 模式沿用纯色。
  ///
  /// 头部的横向渐变**直接关掉**（0.08 → 0）：8 列宽的圆柱渐变在 2 阶色阶上
  /// 只够跨一步，任何非零幅度都会让正中间一整列跳到上一阶，形成一条皮肤色
  /// 竖线——远看像脸上画了一道鼻梁高光，把五官全压掉。脸只有 8×8，明暗
  /// 交给五官自带的投影（眉毛/眼窝/嘴下）就够了。
  void faceFill(int x, int y, int w, int h, double facing) {
    if (rampMode) {
      fillShaded(b, x, y, w, h, headRamp, facing,
          gradient: false, gradientAmount: 0.0);
    } else {
      b.fill(x, y, w, h, base);
    }
  }

  // —— 正面 (8,8) ——
  faceFill(8, 8, 8, 8, FaceLight.front);
  // 正面纵向微渐变（额头亮 → 下巴暗，总幅度约 9%）。
  //
  // 依据：把 559 张真人的脸逐行取均值、对行号做相关，中位数是 +0.42，
  // 也就是手绘脸几乎都在「上亮下暗」地过渡；我们原来是平的（0.06），
  // 一张 8×8 的脸读下来就是一整块平色。脸是画面里最大的一块面，
  // 缺这个梯度比任何碎度问题都更容易被一眼看出来。
  // 只走纵向：横向渐变会让中间一列跳到上一阶，形成鼻梁竖线（旧坑）。
  // 幅度压在 1 阶色阶的十分之一以内，不跨档，所以是「连续过渡」而不是「分层」。
  //
  // **只在 ramp 模式加**：flat 是「旧配方外观冻结」的兼容档
  // （skin_shading_ramp_test「缺省 shading 为 flat，旧配方外观不变」守这条）。
  // 放在外面会让 flat 的脸跟着变一档，实测 hex(11,13) #E8BD93 → #EAC29B，
  // 旧皮肤会静默变脸。
  if (rampMode) {
    final faceBase = headRamp.forLight(FaceLight.front);
    for (var i = 0; i < 8; i++) {
      final d = -0.055 + i * 0.026;
      final c = d >= 0
          ? PixelBuffer.lighten(faceBase, d)
          : PixelBuffer.darken(faceBase, 1.0 + d);
      b.fill(8, 8 + i, 8, 1, c);
    }
  }
  // 脸区逐行底色。紧凑脸重画 y10–14 时必须用这个，而不是一个常量 base：
  // 否则清空出来的一行会和上下渐变对不上，在脸中间留一条亮带（旧坑）。
  ui.Color faceRow(int y) {
    if (!rampMode) return base;
    final fb = headRamp.forLight(FaceLight.front);
    final i = (y - 8).clamp(0, 7);
    final d = -0.055 + i * 0.026;
    return d >= 0
        ? PixelBuffer.lighten(fb, d)
        : PixelBuffer.darken(fb, 1.0 + d);
  }
  _snap('01a_face_base', b);
  if (crest != null) {
    if (r.head.crestStyle == 'horns') {
      b.fill(9, 8, 1, 5, crest);
      b.fill(14, 8, 1, 5, crest);
    } else if (r.head.crestStyle == 'stripe') {
      b.fill(8, 9, 8, 1, crest);
    } else {
      // center：中轴红冠（下段右移 1px，复刻迪迦）。
      for (var j = 0; j < 8; j++) {
        b.set(11 + (j >= 5 ? 1 : 0), 8 + j, crest);
      }
    }
  }
  if (gem != null && r.head.foreheadGem != 'none') {
    b.set(11, 9, gem);
    b.set(12, 9, gem);
  }
  // 面部点缀（A 组）：row 9 是面部唯一一条此前完全空着的行——只有 foreheadGem
  // 占中间 2px（x11–12），其余 6px 从来不画。这里在两侧各铺 2px，读作颧骨高光
  // 或眉骨阴影，把扁平的脸推出骨相。
  //
  // 刻意让开中间那 2px：额头水晶是「发光核心」，位置语义固定，不能被底色盖掉。
  // 也刻意不覆盖 x8 / x15——那是脸的最外缘，压上去会让脸看起来变窄。
  final faceAccent = r.color(r.head.faceAccent);
  if (faceAccent != null && r.head.faceAccent != 'none') {
    b.fill(9, 9, 2, 1, faceAccent);
    b.fill(13, 9, 2, 1, faceAccent);
  }
  // 眼睛相对脸部必须有明度落差，否则远看就是两个看不见的点。
  //
  // 实测问题：迪迦式「黄色眼 + 银白脸」、某些「亮绿眼 + 亮灰脸」的配方，
  // 眼睛与脸颊明度只差 0.00–0.03，角色在游戏里像没有五官。眼睛本身色相对，
  // 只是明度撞了，所以不该改配方——按脸部实际明度自动把眼睛往反方向推一档：
  // 脸偏亮就把眼睛压深，脸偏暗就把眼睛提亮。
  //
  // 只对 ramp 配方生效：flat 配方必须保持历史像素输出完全不变。
  final eyeColor = _adaptiveEyeColor(b, eye, rampMode);

  // B 组：异色瞳。**必须两只眼都给且不同才生效**——只给一只说明模型把槽位
  // 填了一半，这时按"配置不全"忽略，比画出一只异色眼更安全（半残的异色瞳
  // 在远处看就是"一个眼睛坏了"）。
  //
  // 异色瞳的两色同样要过自适应：否则可能一只和脸撞色、一只不撞，左右明度
  // 结构不对称，看起来像贴错图。
  final eyeLPick = r.color(r.head.eyeColorL);
  final eyeRPick = r.color(r.head.eyeColorR);
  ui.Color? hetL, hetR;
  if (eyeLPick != null && eyeRPick != null && eyeLPick != eyeRPick) {
    hetL = _adaptiveEyeColor(b, eyeLPick, rampMode);
    hetR = _adaptiveEyeColor(b, eyeRPick, rampMode);
    if (hetL == hetR) {
      hetL = null;
      hetR = null;
    }
  }
  final pupilStyle = r.shading == 'ramp' ? r.head.pupilStyle : 'auto';

  _drawEyes(b, r.head.eyeStyle, eyeColor, trim,
      pupilStyle: pupilStyle, eyeL: hetL, eyeR: hetR, seed: _eyeSeed(r));
  _snap('01c_eyes', b);

  // 眼睛必须后画、盖回发冠：horns 发冠是 x9 / x14 竖条（第 8–12 行），
  // narrow 眼睛正好也占 x9–10 / x13–14 的第 11 行。发冠先画的话会把每只
  // 眼睛啃掉外侧一列，只剩 1px 可见，远看像「只有两个点」。
  // 这里按「眼睛优先」补回：凡发冠与眼睛相交的像素，还原成眼睛色。
  if (rampMode && crest != null && r.head.crestStyle == 'horns') {
    final style = r.head.eyeStyle;
    if (style == 'detailed' ||
        style == 'lidded' ||
        style == 'upturn' ||
        style == 'narrow' ||
        style == 'dot' ||
        style == 'oval') {
      // 不要在这里重复实现一遍绘制序列——早期版本就是这么写，结果主实现
      // 改了明度算法、这里没跟着改，两边像素不一致，发冠角色的眼睛和
      // 普通角色的眼睛长得不一样。直接复用 _drawEyes，天然同步。
      // oval 也一起收进来：它的位置/宽度现在由 seed 决定，硬编码坐标
      // 会和主实现差一格。
      _drawEyes(b, style, eyeColor, trim,
          pupilStyle: pupilStyle, eyeL: hetL, eyeR: hetR, seed: _eyeSeed(r));
    }
    // 眉毛同理：它在第 10 行，也会被发冠盖掉外侧一列。
    // 这里必须用 _browColorFor 而不是 r.color(h.brow)——后者是原始色，
    // 会把刚才算好的避让结果覆盖掉，导致「修好又被还原」。
    final browFix = _browColorFor(r, eyeColor);
    if (browFix != null) {
      b.fill(9, 10, 2, 1, browFix);
      b.fill(13, 10, 2, 1, browFix);
    }
  }

  _fillJaw(b, 8, r.head.jawStyle, jaw);
  // 面部细节必须画在 jaw 之后：嘴在 14 行、胡须盖 13–15 行，
  // 先画会被下巴底色抹掉。默认全部 'none'，旧配方像素输出不变。
  // 传 eyeColor 而不是让 _drawFaceDetails 自己去 r.color(h.eye)：
  // 眼睛在这里已经被 _drawHead 的自适应推过一档，眉毛必须按「实际画上去的
  // 眼睛色」来避让，否则算出来的差值对不上真实像素（实测会差 0.05-0.08）。
  _drawFaceDetails(b, r, light, eyeColor);
  _snap('01d_face_details', b);

  // B 组眼部轮廓必须在眉毛之后画：眉毛在 row 10 重画 x9–10 / x13–14，
  // 正好是眼型轮廓要覆盖的位置。放在这里保证字段真正可见。
  _applyEyeShape(b, r, eyeColor, hetL, hetR);
  _snap('01e_eye_shape', b);

  // 紧凑五官脸：真人正面脸的 8×8 里，五官集中在中部四行——眉在第 10 行、
  // 眼只有 1 行高（2 格宽里 1 格眼白 1 格虹膜）、鼻子靠 2 格暗影带出、
  // 嘴 2 格宽、下巴留 2 行。我们的五官散在 y10–14，眼 2 行高、嘴横贯 4–6 格，
  // 读起来是吉祥物不是人。这里按配额整套重排，保证内部一致。
  //
  // 必须放在所有五官之后：它是「重画」不是「补丁」，先清空 y10–14 再按新
  // 布局落笔，所以不会被前面的眼型/嘴型/胡须盖回一半。
  // 配额 50% 而不是全量：紧凑脸是「整套重画」，画在眼型/眉型之后，
  // 全量会把 8 档眼型、7 档眉型、10 档嘴型在正面压成同一套站位——
  // 从「千人一面」转成「千人一脸」，是同一个毛病的另一种表现形式。
  // 一半紧凑脸（结构像真人）、一半保留各自的眼型（脸型有区分），两套并存。
  // 面具类（visor / none）没有眼白和嘴的位置，全部跳过。
  var faceCHash = 0x811C9DC5;
  for (final cu in '${r.name}#faceC'.codeUnits) {
    faceCHash ^= cu;
    faceCHash = (faceCHash * 0x01000193) & 0x7FFFFFFF;
  }
  final visorFace = r.head.eyeStyle == 'none' || r.head.eyeStyle == 'visor';
  if (!visorFace && faceCHash % 100 < 50) {
    // 脸颊实际落地色：ramp 模式下脸区是 headRamp 的一阶，而不是配方里的 base。
    // 拿配方 base 去清空/派生五官，会在脸中间留下一块比周围亮一档的方框。
    final faceColor = rampMode ? headRamp.forLight(FaceLight.front) : base;
    _drawCompactFace(b, faceColor, eyeColor, faceAt: faceRow);    // 紧凑脸清空了 y10–14，顺带把刚画好的下颌须一起抹了。胡须是「脸的指纹」
    // 之一，丢掉就等于退回千人一脸，所以按新布局补回来（y14 中段 4px，
    // 与 _drawFaceDetails 的 ramp 路径同宽同色，不重画成围嘴）。
    final beardColor = r.color(r.head.beard);
    if (beardColor != null) {
      final faceLum = _lumOf(r.rawColor(r.head.base) ?? faceColor);
      b.fill(10, 14, 4, 1, _markVsFace(beardColor, faceLum, 0.14));
    }
  }

  // —— 背面 (24,8) ——
  faceFill(24, 8, 8, 8, FaceLight.back);
  if (crest != null) {
    for (var j = 0; j < 8; j++) {
      b.set(27, 8 + j, crest);
      b.set(28, 8 + j, crest);
    }
  }
  // 背面 / 侧面同样走 jawStyle：下颌形状必须六个面一致，否则左右转视角时
  // 下沿一会儿方一会儿圆，比不做更糟。
  _fillJaw(b, 24, r.head.jawStyle, jaw);

  // —— 左右侧 (0,8) (16,8) ——
  // 侧面上部补一块「发面」：真人 588 张里内层头不透明覆盖 78%、外层头只有
  // 31%，差出来的那 47% 就是侧脸——真人把短发画在内层，才敢让外层不铺侧面。
  // 我们内层侧面原来整块是肤色，外层一侧过去就露出亮皮肤（试过，像剃了半边头）。
  // 这里按外层发/帽色补上鬓角与后脑，让「内层侧面是头发」这个前提成立。
  final hairSkin = r.outer.hat == 'none'
      ? null
      : (r.color(r.outer.hat) ?? _autoHairColor(r));
  for (final sx in [0, 16]) {
    faceFill(sx, 8, 8, 8, FaceLight.side);
    if (crest != null) {
      for (var j = 0; j < 8; j++) {
        b.set(sx + 1, 8 + j, crest);
      }
    }
    if (hairSkin != null) {
      final hs =
          rampMode ? ShadeRamp(hairSkin).forLight(FaceLight.side) : hairSkin;
      b.fill(sx, 8, 8, 3, hs);
      b.fill(sx + 5, 11, 3, 2, hs);
    }
    _fillJaw(b, sx, r.head.jawStyle, jaw);
  }

  // —— 顶(8,0) / 底(16,0) ——
  // flat 模式保持旧行为：顶用 palette.light、底用 palette.dark（历史外观）；
  // ramp 模式改用同一材质的色阶：顶面最亮、底面最暗，与六面朝向一致。
  if (rampMode) {
    fillShaded(b, 8, 0, 8, 8, headRamp, FaceLight.top,
        gradient: true, gradientAmount: 0.16);
  } else {
    b.fill(8, 0, 8, 8, light);
  }
  // 顶面也补发色：和侧面同一块「内层短发」。外层有帽时被完全盖住，
  // 只有走「无外层帽」配额的角色才露出来——那时顶面就是短发，不是光头。
  if (hairSkin != null) {
    final ht =
        rampMode ? ShadeRamp(hairSkin).forLight(FaceLight.top) : hairSkin;
    b.fill(8, 0, 8, 8, ht);
  }
  if (crest != null) {
    for (var i = 0; i < 8; i++) {
      b.set(8 + i, 3, crest);
      b.set(8 + i, 4, crest);
    }
  }
  if (rampMode) {
    fillShaded(b, 16, 0, 8, 8, headRamp, FaceLight.bottom,
        gradient: true, gradientAmount: 0.16);
  } else {
    b.fill(16, 0, 8, 8, dark);
  }

  // 头发画在最后：它要盖住顶面整块（俯视看到的是发顶），也会盖掉顶面的
  // 发冠条——发冠与发型在语义上互斥，谁在上面都不算错，但头发是剪影，
  // 优先级更高。
  // hairColor（调色板槽位名那条路）已随字段一起删除：实测模型 3/3 只写
  // hairHex，200 条内置配方零使用，剩下的只有「发色撞上 accent 荧光色」。
  final hairColor0 =
      r.head.hairHex.isNotEmpty ? r.color(r.head.hairHex) : r.color('dark');
  if (hairColor0 != null) {
    // 发色先跟**已画好的脸**拉开明度再落笔：2 阶色阶下深脸 + 深发会并成
    // 一整块暗面，远看没有五官（A/B 里第 2、7 行就是这样）。
    final faceLum = _regionLum(b, 8, 8, 8, 8);
    final hc = _hairVsFace(hairColor0, faceLum);
    _drawHair(b, r.head.hairStyle, hc, ramp: rampMode);
    // 顶面发流必须排在 _drawHair 之后：发型会把整个顶面整块盖掉，画在前面
    // 等于白画（实测色数 5.7 → 5.8，就是这个原因）。
    //
    // 只在 ramp 模式加。flat 是「刻意少色」的平涂档，加一层逐格斑块会把它的
    // 整图色数从 10 顶到 34（skin_shading_ramp_test 的 flat <20 就是守这条）。
    //
    // 基准色取「顶面现在已经画好的那一格」，不要重新用 ShadeRamp 算：算出来
    // 的 top 档比发型实际落笔的色亮一倍，实测头顶均值从 0.30 直接跳到 0.69
    // （真人 0.41），整颗头变成白头。
    if (rampMode) {
      final topBase = b.get(11, 2) ?? hc;
      _hairTopStrands(b, 8, 0, 8, 8, topBase,
          seed: _coverHash('${r.name}#hairtop'));
    }
    _snap('01f_hair', b);  }

  // 面罩也在最后：它必须盖住嘴/胡须/下颌，否则透出来就是「面罩有洞」。
  // eyes 型要传眼睛色进去——面罩把人眼遮死就变成一块黑带，必须留出眼槽。
  final maskColor = r.head.maskHex.isNotEmpty
      ? r.color(r.head.maskHex)
      : (r.color(r.head.maskColor) ?? r.color('dark'));
  if (maskColor != null) {
    _drawMask(b, r.head.maskStyle, maskColor,
        eyeColor: eyeColor, trim: trim);
    _snap('01g_mask', b);
  }
}

/// 头顶发型：只改**剪影覆盖范围**，不引入任何明暗渐变。
///
/// 为什么是剪影而不是纹理：8×8 的脸里加一道渐变只会被限色压平，而剪影
/// （发际线在第几行、两侧留多宽、后脑盖到第几行）在远处就能区分角色。
/// 实测自研 200 张头部两两平均差 32.8、真人 96.0，差的就是这一层。
///
/// 五种发型都跨三个面（正面发际线 + 后脑 + 两侧 + 顶面），所以 3D 转视角
/// 时轮廓会跟着变，不是只在正面贴一块。
/// 发色与脸色的明度差下限。
///
/// 8×8 的脸只有 64 格，头发和皮肤明度靠得太近时，限色会把它们并进同一阶，
/// 整张脸读成一坨暗色。这里把差距兜到 0.17（约 43/255）：脸亮就压暗头发，
/// 脸暗就提亮头发，最多推 6 次防止死循环。
ui.Color _hairVsFace(ui.Color hair, double faceLum) {
  return _markVsFace(hair, faceLum, 0.17);
}

/// 任意「脸上标记色」与脸色的明度差下限（伤疤/胡须/发色共用）。
ui.Color _markVsFace(ui.Color c, double faceLum, double gap) {
  if (faceLum < 0) return c;
  var out = c;
  for (var i = 0; i < 6; i++) {
    if ((_lumOf(out) - faceLum).abs() >= gap) break;
    out = faceLum > 0.5
        ? PixelBuffer.darken(out, 0.74)
        : PixelBuffer.lighten(out, 0.3);
  }
  return out;
}

/// 按 NameMC 真人皮肤实测的**覆盖率**画发型（ramp 路径专用）。
///
/// 为什么要有这一套：`tools/hair_from_namemc.py` 量了 163 张可用真人皮肤的
/// 头部覆盖，分位是 front 3 / side 5 / back 8 / top 1.00。而上面那套按想象
/// 写的 8 档是 front 1–2 / side 2–3 / back 3–6，**整体落在真人分布的
/// 「最薄」10% 里**。真人看到的是一颗被头发包住的头、只有中间一小块脸
/// 露出来；我们画的是「贴了一行头发的大光头」。这是「大同小异」的结构性
/// 原因，跟色数、跟明度都没关系。
///
/// 档位表 (front 发际线行数, side 两鬓行数, back 后脑行数)：
///   crop     (1,2,3)  短寸——真人里最薄的那 10%
///   short    (1,4,8)
///   side     (1,5,8)  侧分（右侧额头多露 2 格）
///   bob      (2,7,8)  齐肩
///   long     (1,8,8)  长发：两鬓整列垂到底
///   bang     (3,5,8)  厚刘海：压到第 10 行，眉毛被盖住（真人里最常见的形态）
///   mohawk   (2,1,8)  中脊
///   bun      (1,3,4)  发髻
///   twintail (1,4,8)  双马尾
///
/// front 超过 2 会把眉毛那一行吃掉——这是真人常态（刘海压眉），不是 bug。
void _drawHairRatio(PixelBuffer b, String style, ui.Color hair) {
  const spec = <String, List<int>>{
    'crop': [1, 2, 3],
    'short': [1, 4, 8],
    'side': [1, 5, 8],
    'bob': [2, 7, 8],
    'long': [1, 8, 8],
    'bang': [3, 5, 8],
    'mohawk': [2, 1, 8],
    'bun': [1, 3, 4],
    'twintail': [1, 4, 8],
    // 后梳露额：正面一行刘海都不留，额头整块露出，只靠两鬓定轮廓。
    // 真人 115 张可判样本里 frontRows=0（完全不遮额头）占 34%，是最大一档，
    // 而旧 12 档里最小也是 1 行 —— 这一大群人此前完全没有对应画法。
    'swept': [0, 2, 6],
    // 旧档位名（存量 100 条配方里可能出现）按同一套覆盖率重新解释：
    'spiky': [1, 3, 8],
    'slick': [1, 2, 4],
    'bowl': [2, 3, 6],
    // —— 非齐刘海一组：正面高度逐列不同，见下方 colSpec ——
    // part     左短右长的斜刘海（向左梳），额头左侧露得多
    // partR    镜像，向右梳
    // curtain  中分/八字：中间开缝露额，两侧垂下来
    // wispy    碎刘海：高度参差，没有一条水平边
    // messy    蓬乱：随机高低，刘海被拨开
    // longpart 斜分 + 两鬓垂到下颌（披肩长发）
    // longpartR 镜像长发
    // ponytail 贴头 + 后脑束起一条马尾
    'part': [2, 5, 8],
    'partR': [2, 5, 8],
    'curtain': [2, 6, 8],
    'wispy': [2, 4, 8],
    'messy': [2, 4, 8],
    'longpart': [2, 8, 8],
    'longpartR': [2, 8, 8],
    'ponytail': [1, 3, 8],
  };
  // 逐列发际线高度（x8..x15）。齐刘海是「8 列同一个数」，所以读起来是一条
  // 水平线；真人绝大多数不是这样——偏分、中分、碎发全是「高度沿 x 变化」。
  // 只加这一张表就能把发型的轮廓语法从 1 个自由度（几行）扩成 8 个自由度。
  const colSpec = <String, List<int>>{
    'part': [1, 1, 1, 2, 2, 2, 3, 3],
    'partR': [3, 3, 2, 2, 2, 1, 1, 1],
    'curtain': [3, 3, 2, 1, 1, 2, 3, 3],
    'wispy': [2, 3, 2, 2, 3, 2, 2, 3],
    'messy': [3, 2, 3, 1, 3, 2, 1, 3],
    'longpart': [1, 1, 1, 2, 2, 2, 3, 3],
    'longpartR': [3, 3, 2, 2, 2, 1, 1, 1],
    'ponytail': [1, 1, 2, 2, 2, 2, 1, 1],
  };
  final s = spec[style] ?? const [1, 4, 8];
  final frontRows = s[0];
  final sideRows = s[1];
  final backRows = s[2];
  final deep = PixelBuffer.darken(hair, 0.72);

  // —— 正面 (8,8) ——
  final cols = colSpec[style];
  if (cols != null) {
    // 非齐刘海：每一列自己的发际线高度，斜度/开缝/参差全在这一行里。
    for (var i = 0; i < 8; i++) {
      b.fill(8 + i, 8, 1, cols[i], hair);
    }
  } else if (style == 'mohawk') {
    // 中脊：中轴 2 列立到第 2 行，两侧发际线只留一格。
    b.fill(11, 8, 2, 2, hair);
    b.set(8, 8, hair);
    b.set(15, 8, hair);
  } else if (style == 'side') {
    // 侧分：右侧额头多露 2 格，发际线从 x10 起。
    b.fill(10, 8, 6, frontRows, hair);
    b.fill(8, 8, 1, 1, hair);
  } else if (style == 'swept') {
    // 后梳：额头整块露，只在两侧太阳穴各留 2 格，形成 M 型发际线。
    // 纯 front=0 什么都不画（3D 里只剩顶面有头发），正面会被读成秃顶；
    // 这 4 个像素就是「有发际线」和「没头发」的分界。
    b.fill(8, 8, 2, 1, hair);
    b.fill(14, 8, 2, 1, hair);
  } else {
    b.fill(8, 8, 8, frontRows, hair);
  }
  // 两鬓：从发际线下面接着往下铺到 sideRows 行。
  if (sideRows > 0) {
    for (final x in [8, 15]) {
      b.fill(x, 8, 1, sideRows, hair);
    }
  }

  // 顶部方向光：8×8 的头部只剩一行「头顶」，整行同一个颜色时头发会读成一块
  // 死板的色块——深发尤其明显（重绘后暗像素占比 0.344 → 0.375，头顶一片黑）。
  // 只提亮最上一行，且只动本来就有头发的像素（swept 的两撇发际线也吃得到）。
  // 用 scale 而不是 lighten：深棕提亮后还是深棕，不会洗成灰。
  final topLit = PixelBuffer.scale(hair, 1.28);
  for (var x = 8; x < 16; x++) {
    final c = b.get(x, 8);
    if (c != null && c.toARGB32() == hair.toARGB32()) {
      b.set(x, 8, topLit);
    }
  }

  // —— 后脑 (24,8) ——
  if (backRows > 0) b.fill(24, 8, 8, backRows, hair);
  if (style == 'bun') {
    b.fill(26, 11, 4, 4, deep);
    b.fill(27, 12, 2, 2, hair);
  } else if (style == 'twintail') {
    b.fill(24, 13, 2, 3, deep);
    b.fill(30, 13, 2, 3, deep);
  } else if (style == 'mohawk') {
    b.fill(27, 11, 2, 5, hair);
  } else if (style == 'ponytail') {
    // 马尾：后脑留一条从顶部垂下来的深色发束，靠这一条和后脑整块区分开。
    b.fill(27, 10, 2, 6, deep);
    b.fill(27, 15, 2, 1, deep);
  } else if (style == 'longpart' || style == 'longpartR') {
    // 披肩长发：后脑底沿加深一阶，读作发梢而不是「后脑一块色板」。
    b.fill(24, 15, 8, 1, deep);
  }

  // —— 两侧 (0,8) (16,8) ——
  if (sideRows > 0) {
    for (final sx in [0, 16]) {
      b.fill(sx, 8, 8, sideRows, hair);
    }
  }
  if (style == 'twintail') {
    for (final sx in [0, 16]) {
      b.fill(sx + 6, 8 + sideRows, 2, 8 - sideRows, hair);
    }
  }

  // —— 顶面 (8,0)：真人 90% 是整块铺满，必须铺，否则读成秃顶 ——
  b.fill(8, 0, 8, 8, hair);
  if (style == 'mohawk') {
    b.fill(11, 0, 2, 8, deep);
  } else if (style == 'bun') {
    b.fill(10, 2, 4, 4, deep);
    b.fill(11, 3, 2, 2, hair);
  } else if (style == 'twintail') {
    b.fill(8, 6, 2, 2, deep);
    b.fill(14, 6, 2, 2, deep);
  } else if (style == 'long' ||
      style == 'bob' ||
      style == 'longpart' ||
      style == 'longpartR') {
    b.fill(8, 6, 8, 2, deep);
  } else if (style == 'ponytail') {
    // 顶面朝后收拢：中轴一缕深色，和贴合的两侧形成「扎起来」的读法。
    b.fill(11, 3, 2, 5, deep);
  }
}

/// 旧几何（flat 路径专用，逐像素必须与历史一致）。
///
/// [ramp] 为真时改走 [_drawHairRatio]：ramp 路径（内置皮肤全部走这条）按
/// 真人皮肤的实测覆盖率画，flat 路径保持历史像素不变。
void _drawHair(PixelBuffer b, String style, ui.Color hair,
    {bool ramp = false}) {
  if (style == 'none') return;
  if (ramp) {
    _drawHairRatio(b, style, hair);
    return;
  }

  // 发色多派生一阶暗色，只在**顶面 / 后脑**用，正面一律不用：
  // 正面 8×8 里的暗阶会被限色压回主色（白做），而顶面和后脑本来就整块同色，
  // 加一阶正好给「发髻 / 中脊 / 发束结」一个轮廓，俯视和背视才有结构。
  final deep = PixelBuffer.darken(hair, 0.72);

  // —— 正面 (8,8)：只用 row 8 与最外两列，眼睛/眉/嘴的行一律不碰 ——
  switch (style) {
    case 'short':
      b.fill(8, 8, 8, 1, hair);
      b.fill(8, 9, 1, 2, hair);
      b.fill(15, 9, 1, 2, hair);
      break;
    case 'swept':
      // flat 路径没有 ramp 的 front=0 概念，退化成「背头」：额头中间留空，
      // 只压两侧鬓角。保证旧 shading 下也不会变成光头。
      b.fill(8, 9, 1, 2, hair);
      b.fill(15, 9, 1, 2, hair);
      break;
    case 'spiky':
      b.fill(8, 8, 8, 1, hair);
      for (final x in [9, 11, 13]) {
        b.set(x, 9, hair);
      }
      b.fill(8, 9, 1, 3, hair);
      b.fill(15, 9, 1, 3, hair);
      break;
    case 'bowl':
      // 齐刘海：发际线压到 row 9，读作少年/蘑菇头。
      b.fill(8, 8, 8, 2, hair);
      b.fill(8, 10, 1, 3, hair);
      b.fill(15, 10, 1, 3, hair);
      break;
    case 'long':
      // 长发：两鬓一路垂到下颌，正面只剩中间 6 列露脸。
      b.fill(8, 8, 8, 1, hair);
      b.fill(8, 9, 1, 7, hair);
      b.fill(15, 9, 1, 7, hair);
      break;
    case 'slick':
      // 背头：发际线高、只留一侧分缝。
      b.fill(9, 8, 6, 1, hair);
      b.fill(14, 9, 2, 1, hair);
      b.fill(8, 9, 1, 2, hair);
      break;
    case 'mohawk':
      // 莫西干：正面只有中轴 2 列立起来，两侧发际线退成一格——
      // 正面的「额头露出多少」是它最好的区分点。
      b.fill(11, 8, 2, 2, hair);
      b.set(8, 8, hair);
      b.set(15, 8, hair);
      break;
    case 'bun':
      // 发髻：正面刻意最干净（整行发际线 + 两鬓各 1 格），
      // 差异全放在顶面那团和后脑，俯视/背视才看得出来。
      b.fill(8, 8, 8, 1, hair);
      b.fill(8, 9, 1, 1, hair);
      b.fill(15, 9, 1, 1, hair);
      break;
    case 'twintail':
      // 双马尾：正面同 bun，两鬓多压 1 行；马尾在两侧面和顶面后方。
      b.fill(8, 8, 8, 1, hair);
      b.fill(8, 9, 1, 2, hair);
      b.fill(15, 9, 1, 2, hair);
      break;
    case 'part':
    case 'partR':
    case 'curtain':
    case 'wispy':
    case 'messy':
    case 'longpart':
    case 'longpartR':
    case 'ponytail':
      // 非齐刘海一组：逐列高度只在 ramp 路径精确，flat 路径退化成同一张阶梯，
      // 但保证旧 shading 下不会变成光头（历史像素不受影响，新档位此前不存在）。
      const flatCols = <String, List<int>>{
        'part': [1, 1, 1, 2, 2, 2, 3, 3],
        'partR': [3, 3, 2, 2, 2, 1, 1, 1],
        'curtain': [3, 3, 2, 1, 1, 2, 3, 3],
        'wispy': [2, 3, 2, 2, 3, 2, 2, 3],
        'messy': [3, 2, 3, 1, 3, 2, 1, 3],
        'longpart': [1, 1, 1, 2, 2, 2, 3, 3],
        'longpartR': [3, 3, 2, 2, 2, 1, 1, 1],
        'ponytail': [1, 1, 2, 2, 2, 2, 1, 1],
      };
      final fc = flatCols[style] ?? const [1, 4, 8];
      for (var i = 0; i < 8; i++) {
        b.fill(8 + i, 8, 1, fc[i], hair);
      }
      break;
  }

  // —— 后脑 (24,8)：盖到第几行决定「后脑勺有多长」 ——
  switch (style) {
    case 'short':
      b.fill(24, 8, 8, 5, hair);
      break;
    case 'spiky':
      b.fill(24, 8, 8, 5, hair);
      for (final x in [25, 27, 29, 31]) {
        b.set(x, 13, hair);
      }
      break;
    case 'bowl':
      b.fill(24, 8, 8, 6, hair);
      break;
    case 'long':
      b.fill(24, 8, 8, 8, hair);
      break;
    case 'slick':
      b.fill(24, 8, 8, 4, hair);
      break;
    case 'mohawk':
      // 后脑只到第 3 行，中脊继续向下延伸成一条竖带。
      b.fill(24, 8, 8, 3, hair);
      b.fill(27, 11, 2, 5, hair);
      break;
    case 'bun':
      // 后脑短，发髻在后脑偏下处结成一团。
      b.fill(24, 8, 8, 3, hair);
      b.fill(26, 11, 4, 4, deep);
      b.fill(27, 12, 2, 2, hair);
      break;
    case 'twintail':
      // 后脑长，底部两侧各结一个发束。
      b.fill(24, 8, 8, 6, hair);
      b.fill(24, 13, 2, 3, deep);
      b.fill(30, 13, 2, 3, deep);
      break;
    case 'part':
    case 'partR':
    case 'curtain':
    case 'wispy':
    case 'messy':
    case 'ponytail':
      b.fill(24, 8, 8, 5, hair);
      break;
    case 'longpart':
    case 'longpartR':
      b.fill(24, 8, 8, 8, hair);
      break;
  }

  // —— 两侧 (0,8) (16,8)：鬓角高度 ——
  const sideRows = {
    'short': 2,
    'spiky': 2,
    'bowl': 3,
    'long': 6,
    'slick': 2,
    'mohawk': 1,
    'bun': 2,
    'twintail': 3,
    'part': 3,
    'partR': 3,
    'curtain': 4,
    'wispy': 3,
    'messy': 3,
    'longpart': 7,
    'longpartR': 7,
    'ponytail': 2,
  };
  final rows = sideRows[style] ?? 2;
  for (final sx in [0, 16]) {
    b.fill(sx, 8, 8, rows, hair);
  }
  // 双马尾：两侧面靠后的 2 列继续往下垂，侧面看是一条马尾。
  if (style == 'twintail') {
    for (final sx in [0, 16]) {
      b.fill(sx + 6, 8 + rows, 2, 8 - rows, hair);
    }
  }

  // —— 顶面 (8,0)：俯视看到的是发顶，整块铺 ——
  //
  // 不铺满会让没铺到的格子露出皮肤色，读成「秃顶」，所以底一律铺满，
  // 靠暗阶在同一块上画出中脊 / 发髻 / 发束的位置。
  b.fill(8, 0, 8, 8, hair);
  switch (style) {
    case 'longpart':
    case 'longpartR':
      b.fill(8, 6, 8, 2, deep);
      break;
    case 'ponytail':
      b.fill(11, 3, 2, 5, deep);
      break;
    case 'mohawk':
      b.fill(11, 0, 2, 8, deep);
      break;
    case 'bun':
      b.fill(10, 2, 4, 4, deep);
      b.fill(11, 3, 2, 2, hair);
      break;
    case 'twintail':
      b.fill(8, 6, 2, 2, deep);
      b.fill(14, 6, 2, 2, deep);
      break;
    case 'long':
      b.fill(8, 6, 8, 2, deep);
      break;
  }
}

/// 面罩：half = 遮下半张脸（row 13–15），eyes = 眼部护目带（row 10–12）。
///
/// eyes 型必须**画完再把眼睛掏出来**：整块压成面罩色后，8×8 的脸就没有任何
/// 视觉锚点，远看是一块黑带（实测第一版就是这样，十张里有三张整张脸读不出
/// 五官）。所以这里在面罩上重画一道窄眼槽，读作「护目镜」而不是「糊住了」。
void _drawMask(PixelBuffer b, String style, ui.Color mask,
    {ui.Color? eyeColor, ui.Color trim = const ui.Color(0xFF303030)}) {
  if (style == 'half') {
    // 只压 row 14–15（嘴与下颌）：压到 row 13 会连鼻影一起吃掉，8×8 的脸
    // 一下少掉 3 行，实测读成「整张脸糊住」。
    b.fill(8, 14, 8, 2, mask);
    return;
  }
  if (style == 'eyes') {
    // 眼部护目带压 2 行（row 10–11），再把眼槽掏出来：
    // 压 3 行时脸的上半部分全黑，远看没有五官。
    b.fill(8, 10, 8, 2, mask);
    if (eyeColor != null) {
      for (final ex0 in [1, 5]) {
        b.fill(8 + ex0, 11, 2, 1, eyeColor);
      }
    }
  }
}

/// 下巴底块（row 14–15，x0..x0+7）。
///
/// 这是面部最大的一块「死色」——原实现无条件 `fill(8,14,8,2)`，16 个像素
/// 一块纯色，占整张脸的 25%。这里在不引入任何新颜色的前提下（仍用 jaw
/// 同一个色），只改变**形状**，让脸的下沿有结构。
///
/// `plain` 必须与历史行为逐像素等价（整块 8×2 填满），否则 208 份旧配方全变。
/// 其余三种造型都只做「减法」——把该是底色的地方留空，不再额外上色，
/// 所以 `colorLimit` 一个色都不会多出来。
void _fillJaw(PixelBuffer b, int x0, String style, ui.Color jaw) {
  switch (style) {
    case 'round':
      // 圆下颌：两角切掉，中段收窄。读作少年感 / 女性角色。
      //   row14  x+1..x+6  （两侧各空 1）
      //   row15  x+2..x+5  （两侧各空 2）
      b.fill(x0 + 1, 14, 6, 1, jaw);
      b.fill(x0 + 2, 15, 4, 1, jaw);
      return;
    case 'jawline':
      // 方下颌 + 下颌线：row14 铺满，row15 只留中间，形成一道"折角"。
      // 读作硬汉 / 机甲 / 重甲角色。注意 row15 两边留空是为了让轮廓收进去，
      // 而不是漏出底色——底色由下层内层像素提供，视觉上就是"脸收窄了"。
      b.fill(x0, 14, 8, 1, jaw);
      b.fill(x0 + 2, 15, 4, 1, jaw);
      return;
    case 'chin':
      // 尖下巴：row14 两侧各空 1，row15 只留最中间 2px。
      // 读作精灵 / 妖精 / 锐利反派。
      b.fill(x0 + 1, 14, 6, 1, jaw);
      b.fill(x0 + 3, 15, 2, 1, jaw);
      return;
    default:
      // plain：历史行为，整块铺满。
      b.fill(x0, 14, 8, 2, jaw);
  }
}

/// B 组：眼部轮廓形状。**必须在 `_drawFaceDetails` 之后调用**。
///
/// 顺序原因见 `_drawEyes` 里 detailed 分支末尾的注释：眉毛在 row 10 重画，
/// 会把这里在 row 10 的覆盖像素吃掉。放到眉毛之后再画，half / round / sharp
/// 才真正可见。
///
/// 只对 `detailed` / `lidded` 生效。这两个是「有行结构」的眼型，还有上眼睑、
/// 下眼睑的位置可动；其余眼型（narrow / dot / upturn / visor）本身只有 1–2
/// 行，再叠轮廓会把眼睛糊成一块。
/// 紧凑五官脸：把正面 y10–14 整套重排成真人比例。
///
/// 依据是 544 张真人皮肤的正面取图——五官只占中部 4 行，眼睛 1 行高、
/// 2 格宽（鼻侧眼白 + 外侧虹膜），嘴 2 格宽，下巴留 2 行做转折。
/// 旧的程序化脸是「眼 2 行 + 嘴一整行」，格子一样多，但排得太散，
/// 8×8 下就读成吉祥物。
///
/// 参数 [base] 必须是**脸区实际落地色**（ramp 模式下的 `headRamp` 一阶），
/// 不是配方里的 base：两者差一档，清空后会在脸中间留一块亮方框。
void _drawCompactFace(PixelBuffer b, ui.Color base, ui.Color eye,
    {ui.Color Function(int y)? faceAt}) {
  ui.Color at(int y) => faceAt?.call(y) ?? base;
  // 清空五官区（x9–14, y10–14），重新分配行。
  for (var y = 10; y <= 14; y++) {
    b.fill(9, y, 6, 1, at(y));
  }
  // 眉：每边只 1 格。真人 544 张的脸部行剖面里，眉那一行只有 1.9 格是
  // 「明显区别于肤色」的，我们原来一边 2 格一画就是 4 格，读成两道粗眉。
  // 反差从 0.62 收到 0.74：真人脸的局部对比很轻，眉是一道「淡影」而不是
  // 两道黑线；压太深，脸就整块变成「白底上几个黑点」，也就没有肤色过渡了。
  final brow = PixelBuffer.darken(at(10), 0.74);
  b.set(9, 10, brow);
  b.set(14, 10, brow);
  // 眼：只有 1 行。鼻侧一格眼白、外侧一格虹膜，朝向才明确。
  // 眼白用肤色的亮一档（0.30），不用瞳孔色：瞳孔常是金/浅蓝，提亮后
  // 在深肤色脸上会变成两根竖直白条；肤色提亮则始终只比皮肤亮一档，
  // 8×8 下刚好读得出「眼窝」，又不抢瞳孔。
  final white = PixelBuffer.lighten(at(11), 0.30);
  final iris = PixelBuffer.darken(eye, 0.25);
  b.set(10, 11, white);
  b.set(9, 11, iris);
  b.set(13, 11, white);
  b.set(14, 11, iris);
  // 鼻影：中间 2 格压一档，把左右眼连成一张脸，而不是两只孤立的眼。
  final nose = PixelBuffer.darken(at(12), 0.92);
  b.set(11, 12, nose);
  b.set(12, 12, nose);
  // 嘴：2 格宽，居中。真人里「一条短横」比「横贯整行」常见得多。
  // 用脸色的暗版而不是角色主色 trim：主色常是红/金，压深就变成红唇。
  final mouth = PixelBuffer.darken(at(13), 0.64);
  b.set(11, 13, mouth);
  b.set(12, 13, mouth);
}

void _applyEyeShape(PixelBuffer b, SkinRecipe r, ui.Color eyeColor,
    ui.Color? eyeL, ui.Color? eyeR) {
  final shape = r.head.eyeShape;
  if (shape == 'auto') return;
  if (r.head.eyeStyle == 'lidded') {
    _applyLiddedEyeShape(b, shape, r, eyeColor, eyeL, eyeR);
    return;
  }
  if (r.head.eyeStyle != 'detailed') return;

  final hetero = eyeL != null && eyeR != null && eyeL != eyeR;
  ui.Color eyeFor(bool canvasLeft) {
    final c = canvasLeft ? eyeR : eyeL;
    return (c == null || _lumOf(c) == 0) ? eyeColor : c;
  }

  for (final ex0 in [1, 5]) {
    final x0 = 8 + ex0;
    final ec = hetero ? eyeFor(ex0 == 1) : eyeColor;
    final lum = _lumOf(ec);

    // **不要直接 `PixelBuffer.darken(ec, k)`**：那个函数是按通道乘以 k，
    // 而 `_drawEyes` 里的睫毛/下眼睑是经 `shade()` 按**明度**换算出来的。
    // 两者口径不同，裸乘出来的色往往比原像素更亮，覆盖上去等于没变——
    // eye round 变体就是因此被判「零像素变化」。这里统一按明度算。
    ui.Color shadeTo(double toL) {
      final t = (toL < 0.10 ? 0.10 : toL);
      return t < lum
          ? PixelBuffer.darken(ec, (t / (lum <= 0 ? 1 : lum)).clamp(0.30, 1.0))
          : PixelBuffer.lighten(ec, ((t - lum) / (1 - lum)).clamp(0.0, 1.0));
    }

    switch (shape) {
      case 'almond':
        // 双眼皮：在 row 9（睫毛上方一格）补一道折线。row 9 是 faceAccent
        // 的地盘，但那只占 x9–10 与 x13–14，与眼睛列完全重合——两者同时存在时
        // 眼型优先（它描述的是眼睛本身，比颧骨高光更必须准确）。
        b.fill(x0, 9, 2, 1, shadeTo(lum * 0.60));
        break;
      case 'wide':
        // 竖向拉宽：row 13 下眼睑整行提亮成眼白，再把 row 11 内格提亮，
        // 眼睛上下各撑开一格，读作"眼睛很大"的少年/少女脸。
        b.fill(x0, 13, 2, 1, PixelBuffer.lighten(ec, 0.30));
        b.set(x0 + (ex0 == 1 ? 0 : 1), 11, PixelBuffer.lighten(ec, 0.18));
        break;
      case 'half':
        // 半闭眼：row 10 的睫毛盖掉一半，内格提亮成"眼皮"。
        // 读作半睁 / 慵懒 / 冷漠，比直接删掉睫毛更有语义。
        b.set(x0, 10, shadeTo(lum * 0.42));
        b.set(x0 + 1, 10, PixelBuffer.lighten(ec, 0.22));
        break;
      case 'sharp':
        // 锐角眼：上眼睑内低外高，形成一道上扬的斜线。读作凶悍 / 狐狸眼。
        //
        // 早期版本只在 row 13 压 1 像素——实测正面脸变化 0，等于没做。
        // 原因是那一格本来就被下眼睑占着，颜色几乎一样。现在改成动 row 10
        // 的睫毛线：外眼角那格压深、内眼角那格提亮成脸底色，斜线的落差才读得出来。
        b.set(x0 + (ex0 == 1 ? 0 : 1), 10, shadeTo(lum * 0.45));
        b.set(x0 + (ex0 == 1 ? 1 : 0), 10, PixelBuffer.lighten(ec, 0.40));
        // 下眼睑外角再压一档，强化斜向收势。
        b.set(x0 + (ex0 == 1 ? 1 : 0), 13, shadeTo(lum * 0.62));
        break;
      case 'round':
        // 圆眼：上下四角都收圆，中段保持虹膜色，读作"圆滚滚"的少年眼。
        // 压深基准必须低于原睫毛（lum*0.55）与下眼睑（lum*0.86），才看得出变化。
        b.set(x0, 10, shadeTo(lum * 0.38));
        b.set(x0 + 1, 10, shadeTo(lum * 0.38));
        b.set(x0, 13, shadeTo(lum * 0.66));
        b.set(x0 + 1, 13, shadeTo(lum * 0.66));
        break;
      default:
        break;
    }
  }
}

/// `lidded` 眼型上的轮廓变体。
///
/// lidded 是「一行虹膜 + 外眼角一格眼睑 + 内眼角一格压深」的三像素结构，
/// 比 detailed 少整整一行下眼睑。所以这里不能照搬 detailed 的坐标，而是
/// **在那一行的上下各借一格**（row top-1 是眉下/眼睑，row top+1 是脸颊），
/// 靠一格的高低差把轮廓读出来。
///
/// 为什么值得做：`lidded` 占实测配方的 52%，是最大的群体；此前它一条
/// eyeShape 都吃不到，等于四分之三的脸共用同一个眼。
void _applyLiddedEyeShape(PixelBuffer b, String shape, SkinRecipe r,
    ui.Color eyeColor, ui.Color? eyeL, ui.Color? eyeR) {
  final v = _eyeVariantOf(_eyeSeed(r));
  final hetero = eyeL != null && eyeR != null && eyeL != eyeR;

  for (final ex0 in [1, 5]) {
    final x0 = 8 + ex0;
    final c = hetero ? (ex0 == 1 ? eyeR : eyeL) : null;
    final ec = (c == null || _lumOf(c) == 0) ? eyeColor : c;
    final lum = _lumOf(ec);
    // 与 detailed 段同一口径：按明度换算，不裸乘通道。
    ui.Color shadeTo(double toL) {
      final t = (toL < 0.10 ? 0.10 : toL);
      return t < lum
          ? PixelBuffer.darken(ec, (t / (lum <= 0 ? 1 : lum)).clamp(0.30, 1.0))
          : PixelBuffer.lighten(ec, ((t - lum) / (1 - lum)).clamp(0.0, 1.0));
    }

    final top = 11 + v.dropRow;
    final innerCol = ex0 == 1 ? x0 + 1 : x0;
    final outerCol = ex0 == 1 ? x0 : x0 + 1;

    switch (shape) {
      case 'almond':
        // 双眼皮折线：把 row top-1 补成「外亮内暗」的两格，读作一道眼皮褶。
        // 外眼角那一格原本就有 +0.14 的提亮，这里只补内眼角。
        b.set(innerCol, top - 1, shadeTo(lum * 0.62));
        break;
      case 'wide':
        // 下眼睑补一格亮：眼睛从 1 行撑到 2 行，读作「眼大」的少年感。
        // 用内眼角列，避开 `outerDrop` 已经占掉的外眼角下一格。
        b.set(innerCol, top + 1, PixelBuffer.lighten(ec, 0.22));
        break;
      case 'half':
        // 半闭：把原本提亮的上眼睑压深，眼睛只剩一条线，读作懒散 / 冷漠。
        b.set(outerCol, top - 1, shadeTo(lum * 0.42));
        break;
      case 'sharp':
        // 锐角：外眼角那格压深、内眼角提亮，一道内高外低的斜线。
        b.set(outerCol, top, shadeTo(lum * 0.45));
        b.set(innerCol, top, PixelBuffer.lighten(ec, 0.20));
        break;
      case 'round':
        // 圆眼：上下一共补三格亮，把单行虹膜围成一个方块。
        b.set(innerCol, top - 1, PixelBuffer.lighten(ec, 0.16));
        b.set(innerCol, top + 1, PixelBuffer.lighten(ec, 0.16));
        b.set(outerCol, top + 1, PixelBuffer.lighten(ec, 0.16));
        break;
      default:
        break;
    }
  }
}

/// 眉毛实际用色。眉毛压在第 10 行、紧贴第 11–12 行的眼睛，两者明度一旦接近，
/// 脸就变成「一条三行深色横带」，眼睛的语义彻底丢失（远看像戴墨镜/没五官）。
///
/// ramp 配方按「实际画上去的眼睛色」(eyeColor，已被自适应推过一档) 判断，
/// 差值不足 0.14 就迭代推向「比眼睛更暗」；眼睛本身已极暗（无压深空间）时
/// 反过来提亮眉毛。flat 配方保持历史像素输出不变，直接返回原色。
ui.Color? _browColorFor(SkinRecipe r, ui.Color eyeColor) {
  final base = r.color(r.head.brow);
  if (base == null) return null;
  if (r.shading != 'ramp') return base;

  final eyeL = _lumOf(eyeColor);
  final pushDark = eyeL > 0.12;
  var cur = base;
  for (var i = 0; i < 8; i++) {
    if ((_lumOf(cur) - eyeL).abs() >= 0.14) break;
    cur = pushDark
        ? PixelBuffer.darken(cur, 0.62)
        : PixelBuffer.lighten(cur, 0.55);
  }
  return cur;
}

/// 眉毛的「个体差异」参数。
///
/// 为什么要做：`Output/brow_profile.py` 量了 117 张有眉的真人皮肤，最宽一行的
/// 像素数分布是 6px 52%、4px 12%、2px 14%、1px 7%——真人一半以上的眉毛一直
/// 铺到脸侧边。而我们的 30 张里 96% 是 4px（每条 2px），因为坐标写死在
/// col1-2 / col5-6。眉毛比眼睛更宽、更靠边，是「所有脸都长一样」里最容易被
/// 眼睛盖过去的那一层。
///
/// 档（browStyle）决定大类，seed 决定这一张的具体宽度和行数。
class _BrowVariant {
  const _BrowVariant(this.wide, this.doubleRow);
  /// 6px（一直铺到脸侧边）vs 4px
  final bool wide;
  /// 两行浓眉
  final bool doubleRow;
}

_BrowVariant _browVariantOf(String style) {
  switch (style) {
    case 'wide':
      return const _BrowVariant(true, false);
    case 'thick':
      return const _BrowVariant(false, true);
    default:
      return const _BrowVariant(false, false);
  }
}

/// 面部细节：眉 (row 10) / 眼 (row 11–12) / 腮红 (row 12) / 鼻 (row 13) /
/// 胡须 (row 14–15) / 伤疤 (col 9–10) / 嘴 (row 14–15)。
///
/// 正面脸只有 8×8 = 64 像素，脸部的每一行都有固定语义，所以坐标不能交给
/// 模型，只能在这里写死。每个字段都是独立开关，值为 'none' 时一个像素都不写。
///
/// 眉毛刻意压在眼睛上沿那一行（第 10 行）而不是再往上一行：戴头发/兜帽的角色
/// 外层刘海会盖住第 8–9 行，眉毛放第 9 行等于永远看不见。放在第 10 行后画，
/// 正好盖掉眼睛的深色上轮廓，读作「浓眉压眼」，是像素皮肤里最省格子的画法。
void _drawFaceDetails(PixelBuffer b, SkinRecipe r, ui.Color light,
    ui.Color eyeColor) {
  final h = r.head;
  // 脸上的「标记色」（伤疤/胡须）必须与脸色拉开明度：它们原先直接取 accent /
  // accent2，遇到亮黄、亮紫时会变成一条横贯全脸的彩色贴纸（实测紫色横条、
  // 金色横条各出现一次），比不画还糟。
  final faceLum = _lumOf(r.rawColor(r.head.base) ?? light);

  // 眉毛：压在眼睛上沿，各 2px，中间留出鼻梁。
  //
  // 眉毛与被它压住的眼睛只差一行，两者明度一旦接近，脸就变成「一条三行深色
  // 横带」，眼睛的语义彻底丢失（远看像戴了墨镜/没有五官）。
  //
  // 修法：ramp 配方按「实际画上去的眼睛色」(eyeColor，已被 _drawHead 自适应
  // 推过一档) 判断，差值不足 0.14 就把眉毛往「比眼睛更暗」方向迭代压暗；
  // 眼睛本身已极暗（无压深空间）时反过来提亮眉毛。flat 配方保持历史输出不变。
  var browColor = _browColorFor(r, eyeColor);
  if (browColor != null) {
    // 眉毛形状只在 ramp 生效，flat 路径必须与历史逐像素一致。
    // 所有形状都只用**同一支 browColor**：8×8 的脸经不起再多一种颜色。
    final ramp = r.shading == 'ramp';
    final style = ramp ? h.browStyle : 'straight';
    final bv = _browVariantOf(style);
    final bc = browColor;
    // 有效列范围：wide 时一直铺到脸侧边（col0 / col7），否则只占 col1-2 / 5-6。
    // thin 时每边收成 1px（col1 / col6）。
    final thin = style == 'thin';
    final leftX = bv.wide ? 8 : 9;
    final leftW = thin ? 1 : (bv.wide ? 3 : 2);
    final rightX = thin ? 14 : 13;
    final rightW = thin ? 1 : (bv.wide ? 3 : 2);
    void leftBrow(int y) => b.fill(leftX, y, leftW, 1, bc);
    void rightBrow(int y) => b.fill(rightX, y, rightW, 1, bc);
    // 眉尾那一格：wide 时已经到脸边，不能再往外延，否则会溢出头部正面 UV。
    final tailL = bv.wide ? leftX : leftX - 1;
    final tailR = bv.wide ? rightX + rightW - 1 : rightX + rightW;

    switch (style) {
      case 'angry':
        // 内低外高：眉心压到第 10 行，眉尾抬到第 9 行 → 皱眉。
        leftBrow(10);
        rightBrow(10);
        b.set(tailL, 9, bc);
        b.set(tailR, 9, bc);
        break;
      case 'sad':
        // 内高外低：眉尾垂到第 10 行 → 八字眉。
        leftBrow(9);
        rightBrow(9);
        b.set(tailL, 10, bc);
        b.set(tailR, 10, bc);
        break;
      case 'arched':
        // 拱形：眉峰在眉身正中抬一格，读作文气 / 女性 / 贵族。
        leftBrow(10);
        rightBrow(10);
        b.set(leftX + leftW ~/ 2, 9, bc);
        b.set(rightX + rightW ~/ 2, 9, bc);
        break;
      default:
        // straight / wide / thin / thick。宽度和行数由 variant 决定，
        // 不再写死「两条 2px 横线」——那是 96% 的脸长得一样的主因。
        leftBrow(10);
        rightBrow(10);
        if (bv.doubleRow) {
          leftBrow(9);
          rightBrow(9);
        }
    }
  }

  // 腮红：两颊最外侧各 1px，压在眼睛下缘。
  final blush = r.color(h.blush);
  if (blush != null) {
    if (r.shading == 'ramp' && h.blushStyle == 'band') {
      // 横带：从两颊横向铺到鼻梁两侧，读作「血气上涌/害羞」。
      b.fill(8, 12, 3, 1, blush);
      b.fill(13, 12, 3, 1, blush);
    } else {
      b.set(8, 12, blush);
      b.set(15, 12, blush);
    }
  }

  // 鼻影：脸中轴下方 2px，位置略低于双眼。
  final nose = r.color(h.nose);
  if (nose != null) {
    final ns = r.shading == 'ramp' ? h.noseStyle : 'line';
    if (ns == 'dot') {
      b.set(11, 13, nose);
    } else if (ns == 'bridge') {
      // 鼻梁：一列竖影，比单个点更有立体感，且不占横向空间。
      b.fill(11, 12, 1, 2, nose);
    } else {
      b.fill(11, 13, 2, 1, nose);
    }
  }

  // 伤疤：位置由 scarStyle 决定（默认 cheekL 与历史完全一致）。
  final scar0 = r.color(h.scar);
  final scar = scar0 == null ? null : _markVsFace(scar0, faceLum, 0.16);
  if (scar != null) {
    switch (h.scarStyle) {
      case 'cheekR':
        b.set(13, 12, scar);
        b.set(14, 13, scar);
        b.set(13, 14, scar);
        break;
      case 'brow':
        // 斜过眉骨：从右眉外侧拉到左额，读作「老兵/久战」。
        b.set(13, 10, scar);
        b.set(12, 10, scar);
        b.set(11, 11, scar);
        b.set(10, 11, scar);
        break;
      case 'cross':
        // 交叉两道：横过鼻梁 + 一道竖痕。横的那道只给 3px（原先 6px 等于在
        // 脸上画一条横贯色带，8×8 里直接盖掉双颊）。
        b.fill(11, 12, 3, 1, scar);
        b.fill(12, 11, 1, 3, scar);
        break;
      default:
        b.set(10, 12, scar);
        b.set(9, 13, scar);
        b.set(10, 14, scar);
    }
  }

  // 胡须：下半张脸铺色（只占 2 行，留出第 13 行给鼻子），嘴稍后重画。
  // 宽度收窄到 6px（col 9–14），色彩同样要跟脸拉开明度——原先 8px 满宽 + 
  // 金色 accent 就是一条横贯下巴的亮带。
  final beard0 = r.color(h.beard);
  if (beard0 != null) {
    final bc = _markVsFace(beard0, faceLum, 0.14);
    if (r.shading == 'ramp') {
      // ramp 路径只铺 row 14 中段 4px：铺满两行 6px 会把下半张脸压成一整块
      // （实测读成「围嘴」或「胡子盖住了嘴」），8×8 里胡须只能是「暗示」。
      b.fill(10, 14, 4, 1, bc);
    } else {
      // flat 路径保持历史逐像素不变（skin_expression_test 锁着这个形状）。
      b.fill(9, 14, 6, 2, bc);
    }
  }

  // 嘴：最后画，任何样式都不会被下巴/胡须盖住。
  final mouth = r.color(h.mouth);
  if (mouth == null) return;
  final ramp = r.shading == 'ramp';

  // flat 路径必须与历史逐像素一致（skin_expression_test 锁着这个形状），
  // 所以位置/宽度变异只在 ramp 下生效。
  final mv = ramp ? _mouthVariantOf(_eyeSeed(r)) : const _MouthVariant(14, 4, 0);
  final top = mv.topRow;
  final mw = mv.width;
  var mx = 10 + mv.dx;
  if (mx < 8) mx = 8;
  // 右端不能顶到 col15：那是下颌折角，画上去整条下巴读成一横带。
  if (mx + mw > 15) mx = 15 - mw;
  final midL = mx + 1;
  final midR = mx + mw - 2;
  final hasMid = mw >= 4 && midR >= midL;
  final hasBelow = top < 15;

  if (ramp) {
    // 牙齿色：palette.light 在真实配方里常是外套的金色/橙色，直接拿来当
    // 牙齿会画成「一口金牙」（A/B 里出现过）。8×8 上牙齿只有 1–2 个像素，
    // 只负责读成「亮」，所以从唇色往白提亮，不继承衣服的色相。
    final teeth = PixelBuffer.lighten(mouth, 0.85);
    if (h.mouthStyle == 'wide') {
      // 满宽嘴：真人 57% 的嘴最宽一行就是 6px。
      b.fill(mx, top, mw, 1, mouth);
      return;
    }
    if (h.mouthStyle == 'open') {
      // 张嘴：上唇一行，口腔压暗一行——两行才读得出「张开」。
      b.fill(mx, top, mw, 1, mouth);
      if (hasBelow) {
        b.fill(mx + (mw - 2) ~/ 2, top + 1, 2, 1,
            PixelBuffer.darken(mouth, 0.55));
      }
      return;
    }
    if (h.mouthStyle == 'smirk') {
      // 坏笑：只有一侧上扬——8×8 里最省的「表情」写法。
      b.fill(mx, top, mw - 1, 1, mouth);
      b.set(mx + mw - 1, top - 1, mouth);
      return;
    }
    if (h.mouthStyle == 'pout') {
      // 嘟嘴：窄而圆，两行各一格错位。真人里嘴唇收拢的形态，
      // 过去完全没有——所有角色都是横线，嘟嘴是最便宜的破同款手段。
      b.fill(mx + 1, top, 2, 1, mouth);
      if (hasBelow) b.set(mx + 2, top + 1, PixelBuffer.darken(mouth, 0.7));
      return;
    }
    if (h.mouthStyle == 'lips') {
      // 厚唇：上唇 + 唇缝，两行宽度差 2px，读作「有厚度的嘴唇」。
      b.fill(mx, top, mw, 1, mouth);
      if (hasBelow) {
        b.fill(mx + 1, top + 1, mw - 2, 1, PixelBuffer.darken(mouth, 0.66));
      }
      return;
    }
    if (h.mouthStyle == 'smile') {
      // 嘴角上扬：两角在上、中间落到下一行形成向下的弧。
      if (hasMid && hasBelow) {
        b.set(mx, top, mouth);
        b.set(mx + mw - 1, top, mouth);
        b.fill(midL, top + 1, midR - midL + 1, 1, mouth);
      } else {
        b.fill(mx, top, mw, 1, mouth);
      }
      return;
    }
    if (h.mouthStyle == 'grim') {
      // 紧咬牙关：一条直线 + 两端下压。
      b.fill(mx, top, mw, 1, mouth);
      if (hasBelow) {
        b.set(mx, top + 1, mouth);
        b.set(mx + mw - 1, top + 1, mouth);
      }
      return;
    }
    if (h.mouthStyle == 'grin') {
      // 露齿笑：上唇线 + 中间两颗亮牙。
      b.fill(mx, top, mw, 1, mouth);
      if (hasBelow) b.fill(mx + (mw - 2) ~/ 2, top + 1, 2, 1, teeth);
      return;
    }
    if (h.mouthStyle == 'fang') {
      // 咧嘴 + 单颗獠牙。
      b.fill(mx, top, mw, 1, mouth);
      if (hasBelow) b.set(mx + (mw - 2) ~/ 2, top + 1, teeth);
      return;
    }
    // line：平直一条，但位置和宽度跟着 variant 走。
    b.fill(mx, top, mw, 1, mouth);
    return;
  }

  // —— 以下为 flat 历史路径，坐标写死，逐像素不可改。——
  if (h.mouthStyle == 'smile') {
    // 嘴角上扬：两角在第 14 行，中间落到第 15 行形成向下的弧。
    b.set(10, 14, mouth);
    b.set(13, 14, mouth);
    b.set(11, 15, mouth);
    b.set(12, 15, mouth);
  } else if (h.mouthStyle == 'grim') {
    // 紧咬牙关：一条直线 + 两端下压。
    b.fill(10, 14, 4, 1, mouth);
    b.set(10, 15, mouth);
    b.set(13, 15, mouth);
  } else if (h.mouthStyle == 'grin') {
    // 露齿笑：上唇线 + 下排牙齿用亮色。
    b.fill(10, 14, 4, 1, mouth);
    b.fill(11, 15, 2, 1, light);
  } else if (h.mouthStyle == 'fang') {
    // 咧嘴 + 单颗獠牙。
    b.fill(10, 14, 4, 1, mouth);
    b.set(11, 15, light);
  } else {
    // line：平直一条。
    b.fill(10, 14, 4, 1, mouth);
  }
}

/// 嘴的「个体差异」参数，和 [_EyeVariant] / [_BrowVariant] 同一套思路。
///
/// 为什么要做：`Output/mouth_profile.py` 量了 201 张真人皮肤（偏红判定，
/// 124 张有效）：最宽一行 6px 占 57%、2px 13%、4px 9%、5px 8%、3px 7%、
/// 1px 6%。而我们 29 张自研里 79%（暗系）到 89%（红系）是同一个 6px。
/// 更糟的是坐标全写死 x10..13，等于所有角色的嘴是同一张嘴平移都没平移。
///
/// 真人嘴的分布不像眼睛那么散（宽 6px 仍然是多数），所以这里只给三个
/// 自由度：顶行、宽度、水平偏移——够把「同一张嘴」打散，又不至于把嘴
/// 画到下巴上。
class _MouthVariant {
  const _MouthVariant(this.topRow, this.width, this.dx);
  /// 嘴顶行（绝对行号）：14 是常态，15 让嘴更靠下颌。
  final int topRow;
  /// 嘴宽 2..6，按真人分布抽。
  final int width;
  /// 水平偏移 -1/0/1，多数居中。
  final int dx;
}

_MouthVariant _mouthVariantOf(int seed) {
  final h = seed == 0 ? 0 : (seed ~/ 31) & 0x7fffffff;
  final a = h % 100;
  final b = (h ~/ 100) % 100;
  final c = (h ~/ 10000) % 100;
  // 宽度按真人实测：6px 57%、2px 13%、4px 9%、5px 8%、3px 7%
  final width = a < 57
      ? 6
      : a < 70
          ? 2
          : a < 79
              ? 4
              : a < 87
                  ? 5
                  : 3;
  // 顶行：真人 90% 落在 row13，但我们的眼睛下睑占到 row13，
  // 直接搬过来会和眼睛连成一片。折中放在 14 / 15。
  final topRow = b < 85 ? 14 : 15;
  final dx = c < 62 ? 0 : (c < 81 ? -1 : 1);
  return _MouthVariant(topRow, width, dx);
}

/// 眼睛的「个体差异」参数。
///
/// 为什么必须做：把 201 张真人皮肤的头部正面叠成平均脸，结果是一片模糊；
/// 把 30 张自研皮肤叠起来，却是一个清晰的黑框。这不说明真人眼睛不清楚，
/// 说明**真人的眼睛位置和形状高度分散，我们的所有角色共用同一个模子**。
///
/// 实测（`Output/eye_shape_profile.py`）：
///   - 眼睛主行落在 head row2 的：真人 56%，自研 93%
///   - 轮廓签名前 4 种合计：真人 33%，自研 67%
///   即「多样性的差距是 2 倍」，而不是「形状画错了」。
///
/// 真人的多样性来自「同一结构里位置和宽度不同」，不是「结构完全不同」。
/// 所以同一个 eyeStyle 在不同角色身上必须长得不一样：这里从 seed（配方名
/// 的哈希）派生三个自由度，全部确定性——同一配方重复渲染完全一致，
/// 不同配方则真的不同。概率按真人样本校准。
class _EyeVariant {
  const _EyeVariant(this.dropRow, this.width, this.outerDrop);
  /// 整体下移行数 0/1（真人 44% 的眼睛重心落在 row3–5）
  final int dropRow;
  /// 单眼宽度 1/2（真人单眼平均宽度 1.0 与 2.0–2.5 各占约 30%/55%）
  final int width;
  /// 外眼角是否多压一格（做出上扬/下垂的斜势）
  final bool outerDrop;
}

_EyeVariant _eyeVariantOf(int seed) {
  final h = seed == 0 ? 0 : seed & 0x7fffffff;
  final a = h % 100;
  final c = (h ~/ 100) % 100;
  final d = (h ~/ 10000) % 100;
  return _EyeVariant(
    a < 44 ? 1 : 0,
    d < 30 ? 1 : 2,
    c < 50,
  );
}

/// 眼睛变异的种子：取配方名做 FNV-1a。
///
/// 不用 `String.hashCode`：它的取值不保证跨 Dart 版本稳定，配方同名换一次
/// SDK 就可能换一张脸。FNV 是纯算术，写死在代码里，永远同一个结果。
int _eyeSeed(SkinRecipe r) {
  var h = 2166136261;
  for (var i = 0; i < r.name.length; i++) {
    h = ((h ^ r.name.codeUnitAt(i)) * 16777619) & 0x7fffffff;
  }
  return h;
}

void _drawEyes(PixelBuffer b, String style, ui.Color eye, ui.Color trim,
    {String pupilStyle = 'auto', ui.Color? eyeL, ui.Color? eyeR, int seed = 0}) {
  if (style == 'none') return;
  final v = _eyeVariantOf(seed);
  if (style == 'visor') {
    b.fill(9, 11, 6, 2, eye);
    b.fill(9, 10, 6, 1, trim);
    return;
  }
  if (style == 'narrow' || style == 'dot') {
    // 一条横线 / 一个点。真人里「1 行」的眼睛占 8.5%，是仅次于四行的第二大
    // 群体，旧版只有 narrow 一种，且宽度写死 2px，30 张里只有 3 张用到。
    final top = 10 + v.dropRow;
    for (final ex0 in [1, 5]) {
      final x0 = 8 + ex0;
      if (style == 'dot') {
        b.set(ex0 == 1 ? x0 + 1 : x0, top + 1, eye);
      } else {
        b.fill(x0, top + 1, v.width, 1, eye);
        // 上沿不再整条压 trim：2px 黑线会把细缝变成「一道黑带 + 一道色带」，
        // 比原来的方块还重。只在外眼角点一格，够读成上眼睑。
        b.set(ex0 == 1 ? x0 : x0 + 1, top, trim);
      }
    }
    return;
  }
  if (style == 'upturn') {
    // 上扬眼：外眼角高、内眼角低，两格斜排。读作凶悍 / 狐狸眼 / 猫瞳。
    // 这是真人轮廓里「上升型」那一类的像素最小表达——3 行结构放不进斜线，
    // 斜线必须靠两格错位才读得出来。
    final top = 11 + v.dropRow;
    for (final ex0 in [1, 5]) {
      final x0 = 8 + ex0;
      final innerCol = ex0 == 1 ? x0 + 1 : x0;
      final outerCol = ex0 == 1 ? x0 : x0 + 1;
      b.set(outerCol, top - 1, eye);
      b.set(outerCol, top, eye);
      b.set(innerCol, top, PixelBuffer.lighten(eye, 0.18));
      // 下眼睑只压外眼角一格，收住斜势；整条会变回横带。
      b.set(outerCol, top + 1, PixelBuffer.darken(eye, 0.62));
    }
    return;
  }
  if (style == 'lidded') {
    // 单睑日常眼：一行虹膜 + 外眼角一格弱眼睑，总共 3 个像素。
    // 真人样本里最常见的就是这一种——干净、不抢戏。
    //
    // 早期版本把上面一整行两格都提亮成眼睑，结果 2x2 满格，读出来还是方块
    // （只是从黑方孔变成白方孔）。这里只保留外眼角那一格、且提亮幅度压到
    // 0.14：眼睑是「一点点」，不是「一条白边」。
    final top = 11 + v.dropRow;
    // 真人皮肤的 lidded 眼几乎都是「两格并列、靠鼻侧一格是眼白」。我们
    // 原来是两格同色 + 内格压深，读出来是一道横条，没有眼睛的方向。
    // 这里按配额把内格换成眼白（虹膜色提亮，不用纯白——纯白在暗脸上像贴纸）。
    final whiteEye = (seed & 0x7FFFFFFF) % 100 < 60;
    for (final ex0 in [1, 5]) {
      final x0 = 8 + ex0;
      final innerCol = ex0 == 1 ? x0 + 1 : x0;
      final outerCol = ex0 == 1 ? x0 : x0 + 1;
      b.fill(x0, top, v.width, 1, eye);
      b.set(outerCol, top - 1, PixelBuffer.lighten(eye, 0.14));
      if (whiteEye) {
        b.set(innerCol, top, PixelBuffer.lighten(eye, 0.66));
        b.set(outerCol, top, PixelBuffer.darken(eye, 0.74));
      } else {
        // 内眼角压一点：让眼睛有朝向，不是一块居中色块。
        b.set(innerCol, top, PixelBuffer.darken(eye, 0.80));
      }
      if (v.outerDrop) {
        b.set(outerCol, top + 1, PixelBuffer.darken(eye, 0.88));
      }
    }
    return;
  }
  if (style == 'detailed') {
    // 四行结构眼（插画感），参考真实皮肤的成熟画法：
    //
    //   row10  上睫毛/眉压线   —— 深色，托住整只眼
    //   row11  眼睑高光/眼白   —— 提亮，做出球面感
    //   row12  虹膜            —— 眼睛主色
    //   row13  瞳孔 + 反光点   —— 最深，再点缀一个亮像素当高光
    //
    // 关键约束：所有「内部结构」必须留在同一个明度族里，靠 ±0.15 的微差
    // 分层，绝不能一路压到近黑。早期版本用 darken(eye, 0.62/0.80) 一路压，
    // 结果眼睛主体（本身常是深色）被压成 0.06 的纯黑，四行读出来是
    // "黑/高光/黑/黑"——比原来的 2x2 方块更碎。正确做法是在眼睛色的
    // 明度附近做小幅偏移。
    final eyeLum = _lumOf(eye);
    // 暗侧偏移：最多把明度压到 eyeLum 的 70%，且不低于 0.10，避免糊成纯黑
    ui.Color shade(double toL) {
      final t = (toL < 0.10 ? 0.10 : toL);
      return t < eyeLum
          ? PixelBuffer.darken(eye, (t / (eyeLum <= 0 ? 1 : eyeLum)).clamp(0.30, 1.0))
          : PixelBuffer.lighten(eye, ((t - eyeLum) / (1 - eyeLum)).clamp(0.0, 1.0));
    }

    // 睫毛 0.55 太硬：那相当于一根 1px 纯黑线压在眼睛上沿，放大后读作
    // 「上边框」，和右边的下睑一起把眼睛框成矩形。0.70 保留层次但不抢边。
    final lashes = shade(eyeLum * 0.70);          // 上睫毛：压暗但不死黑
    final irisDark = shade(eyeLum * 0.78);        // 虹膜内圈：只深一点
    // 眼睑高光 / 反光点**必须设上限**：`lighten(eye, 0.75)` 对 #1A0C06 这种
    // 近黑眼色会一路推到接近白色的肉粉，四只眼 2×2 一亮，整张脸读出来
    // 就是「一枚浅色十字」，眼睛反而消失。改成按目标明度算并夹住上沿。
    final lidLight = shade((eyeLum + 0.20).clamp(0.0, 0.60));
    final glint = shade((eyeLum + 0.32).clamp(0.0, 0.70));
    final lowerLid = shade(eyeLum * 0.86);        // 下眼睑：极轻

    // B 组：异色瞳。左眼（角色自身视角的左）在画布右侧，右眼在左侧——
    // 面向观众时角色的左手边是我们的右边。这里按「观众视角」的左/右落位，
    // 与模型描述「左眼蓝右眼金」的直觉一致。
    ui.Color eyeFor(bool isCanvasLeft) {
      final c = isCanvasLeft ? eyeR : eyeL;
      return (c == null || _lumOf(c) == 0) ? eye : c;
    }
    bool hetero = (eyeL != null && eyeR != null) && eyeL != eyeR;

    for (final ex0 in [1, 5]) {
      final x0 = 8 + ex0;
      final inner = ex0 == 1; // 靠鼻梁的那只眼，反光点位置镜像
      // 异色瞳时每只眼用自己的色重算结构，否则左右明度结构会错位。
      final ec = hetero ? eyeFor(inner || ex0 == 1) : eye;
      final lum = hetero ? _lumOf(ec) : eyeLum;
      ui.Color shadeC(double toL) {
        if (!hetero) return shade(toL);
        final t = (toL < 0.10 ? 0.10 : toL);
        return t < lum
            ? PixelBuffer.darken(ec, (t / (lum <= 0 ? 1 : lum)).clamp(0.30, 1.0))
            : PixelBuffer.lighten(ec, ((t - lum) / (1 - lum)).clamp(0.0, 1.0));
      }
      final lashesC = hetero ? shadeC(lum * 0.55) : lashes;
      final irisDarkC = hetero ? shadeC(lum * 0.78) : irisDark;
      final lidLightC = hetero ? shadeC((lum + 0.20).clamp(0.0, 0.60)) : lidLight;
      final glintC = hetero ? shadeC((lum + 0.32).clamp(0.0, 0.70)) : glint;
      final lowerLidC = hetero ? shadeC(lum * 0.86) : lowerLid;

      // 眼睛几何：top 由 variant 决定，让同一个 detailed 在不同角色身上
      // 有 2 个垂直位置。旧版四行全部写死 row10–13，30 张里 28 张眼睛重心
      // 落在同一行——把 30 张叠成平均脸就是一个清晰的黑框。
      final top = 10 + v.dropRow;
      final lidRow = top + 1;
      final irisRow = top + 2;
      final lowerRow = top + 3;
      // 靠太阳穴的一格 / 靠鼻梁的一格。旧版用了 inner/outer 两个变量名，
      // 但两者的实际落位都对到内侧，命名与位置相反，改到这里统一。
      final innerCol = ex0 == 1 ? x0 + 1 : x0;
      final outerCol = ex0 == 1 ? x0 : x0 + 1;

      // 上睫毛：只压「外侧一格」，不再整条 2px 铺满。
      // 整条 2px 是「矩形眼」最直接的成因——加上 row13 的下睑整条，
      // 上下两条硬边把眼睛框成一个方孔，中间的球面结构全部失效。
      b.set(outerCol, top, lashesC);
      // 眼睑：外侧格亮、内侧格虹膜色，做出球面
      b.set(outerCol, lidRow, lidLightC);
      b.set(innerCol, lidRow, ec);
      // 虹膜主体
      b.fill(x0, irisRow, 2, 1, ec);
      // 瞳孔：内侧一格只深一点，保留虹膜边缘
      b.set(innerCol, irisRow, irisDarkC);
      // 反光点：最外侧一格提亮，这是「眼睛有神」的关键
      b.set(outerCol, lidRow, glintC);
      // 下眼睑：只在内侧点一格极轻的暗，收住下沿。
      // 旧版是整条 2px，那正是「下边框」。且 lowerRow 越过 row13 时
      // （dropRow=1）会撞上嘴巴行，直接不画。
      if (lowerRow <= 13) {
        b.set(innerCol, lowerRow, lowerLidC);
        if (v.outerDrop) b.set(outerCol, lowerRow, lowerLidC);
      }
    }

    // B 组：瞳孔样式。只在 detailed 生效——它是唯一真正画出瞳孔的结构眼。
    // 全部落在虹膜行，默认 auto 时一个像素都不写。
    // 行号必须跟着 variant 走：旧版写死 row 11/12，一旦 dropRow=1，
    // 瞳孔会被画到眼睛上方的眼睑行，读作「眼睛上面长了个黑点」。
    if (pupilStyle != 'auto') {
      final pTop = 10 + v.dropRow;
      final pLid = pTop + 1;
      final pIris = pTop + 2;
      for (final ex0 in [1, 5]) {
        final x0 = 8 + ex0;
        final ec = hetero ? eyeFor(ex0 == 1) : eye;
        final pupil = PixelBuffer.darken(ec, 0.42);
        // 竖瞳：外格深、内格更深的"竖条"，兽类/龙类辨识符号。
        // 圆瞳：外格深、内格回到虹膜色，读作圆孔。
        // 无瞳：整行虹膜色，做成"发光"或"空洞"眼——很省色，也很抢戏。
        switch (pupilStyle) {
          case 'vertical':
            b.set(x0, pIris, ec);
            b.set(x0 + 1, pIris, pupil);
            b.set(x0 + 1, pLid, pupil);
            break;
          case 'round':
            b.set(x0, pIris, ec);
            b.set(x0 + 1, pIris, pupil);
            break;
          case 'slit':
            b.set(x0, pIris, pupil);
            b.set(x0 + 1, pIris, ec);
            break;
          case 'none':
            b.fill(x0, pIris, 2, 1, ec);
            break;
          default:
            break;
        }
      }
    }

    // B 组：眼部轮廓形状交给外层 `_applyEyeShape` 统一处理。
    //
    // 不能在这里画：眉毛紧接着会在 row 10 重画（x9–10 / x13–14），
    // 正好吃掉 half / round / sharp 的覆盖像素。实测直接把 half 变体
    // 压成「零像素变化」——字段接上了但完全没生效。这是本项目踩过多次的
    // 同类坑：**绘制顺序决定了字段是否真的可见**，不是接上字段就完事。
    return;
  }
  // oval：椭圆眼 + 深色上轮廓。配额最低（4%）——它本质就是一块 2×2 方块，
  // 正是「眼睛像矩形」被投诉得最狠的那一档，只留给明确描述为「机械眼/
  // 发光圆眼」的角色。位置和宽度仍按 variant 变，避免满屏同款方块。
  for (final ex0 in [1, 5]) {
    final x0 = 8 + ex0;
    final top = 10 + v.dropRow;
    b.fill(x0, top + 1, v.width, 2, eye);
    b.fill(x0, top, v.width, 1, trim);
  }
}

/// 身体 8×12×4：front(20,20) back(32,20) right(16,20) left(28,20) top(20,16) bottom(28,16)
/// 躯干正面小件（纽扣 / 拉链 / 口袋 / 缝线 / 补丁 / 腰带），画在外层之后。
///
/// 为什么不是 `_drawBody` 的一部分：外层夹克默认开启并整片覆盖躯干，画在内层
/// 的细节会被完全遮住。第一版就是这样——API 三条配方 detail 全部填对，成品上
/// 一颗纽扣都看不见。所以这里做成 `_drawOuter` 之后的一次独立覆盖。
///
/// 色：`auto` 按底色亮度取中性灰；模型给了色名/hex 就用它，但与底色亮度差
/// 小于 0.15 时仍退回中性灰——1 像素埋在布里等于没画。
void _drawBodyDetail(PixelBuffer b, SkinRecipe r, ui.Color base) {
  final kind = r.body.detail;
  if (kind == 'none' || kind.isEmpty) return;
  final lum = base.computeLuminance();
  final autoCol =
      lum > 0.45 ? const ui.Color(0xFF6E6E6E) : const ui.Color(0xFFC0C0C0);
  var col = autoCol;
  if (r.body.detailColor != 'auto') {
    final c = r.color(r.body.detailColor);
    if (c != null) {
      final cl = c.computeLuminance();
      if ((cl - lum).abs() >= 0.22) {
        col = c;
      } else {
        // 模型给了色相（黄铜/银/皮革）但明度跟底色太近，1px 会埋进布里。
        // 保住色相、把整体亮度缩放到目标位置（深底往下推、浅底往上推）。
        // 这里不用 HSLColor：本文件只 import dart:ui，按 RGB 等比缩放即可，
        // 色相与饱和在等比缩放下一并保持不变。
        final target = lum > 0.45 ? lum - 0.28 : lum + 0.28;
        final ratio = target / (cl < 0.02 ? 0.02 : cl);
        final v = c.toARGB32();
        col = ui.Color.fromARGB(
          255,
          (((v >> 16) & 0xFF) * ratio).clamp(0, 255).round(),
          (((v >> 8) & 0xFF) * ratio).clamp(0, 255).round(),
          ((v & 0xFF) * ratio).clamp(0, 255).round(),
        );
      }
    }
  }
  // 躯干正面 UV 原点 (20,20)，8 列 × 12 行。col 0/7 是侧条，留白不碰。
  const x = 20, y = 20;
  void px(int c, int rr) => b.set(x + c, y + rr, col);
  switch (kind) {
    case 'buttons':
      for (var rr = 2; rr <= 6; rr += 2) {
        px(4, rr);
      }
    case 'zipper':
      // 连续竖线 + 底部一个小拉链头。旧版只有 4 格竖线，在 8px 宽的躯干上
      // 太短，和 stitch 的竖点列分不开。
      for (var rr = 1; rr <= 6; rr++) {
        px(3, rr);
      }
      px(2, 6);
      px(4, 6);
    case 'pocket':
      // 带翻盖的方形口袋轮廓：row8 整条翻盖，row9 只留两侧，row10 封底。
      // 旧版 = row9 横线 + row10 正中一点，读出来是个倒 T / 一块污渍。
      for (var c = 3; c <= 5; c++) {
        px(c, 8);
      }
      px(3, 9);
      px(5, 9);
      for (var c = 3; c <= 5; c++) {
        px(c, 10);
      }
    case 'stitch':
      // 贴左右侧缝的虚线（col 1 / col 6，隔行）。旧版画在 col2 —— 一条居中
      // 偏左的竖点列，肉眼读成「一排纽扣」，和 buttons 撞了。
      for (var rr = 1; rr <= 10; rr += 2) {
        px(1, rr);
        px(6, rr);
      }
    case 'patch':
      for (var c = 5; c <= 6; c++) {
        for (var rr = 3; rr <= 4; rr++) {
          px(c, rr);
        }
      }
    case 'belt':
      for (var c = 1; c <= 6; c++) {
        px(c, 7);
      }
    default:
      break;
  }
}

/// 内层细节的选择器：FNV-1a，同名必得同结果。
int _detailHash(String name) {
  var h = 0x811C9DC5;
  for (final cu in '$name#innerDetail'.codeUnits) {
    h ^= cu;
    h = (h * 0x01000193) & 0x7FFFFFFF;
  }
  return h;
}

/// 露肤配额的哈希。与 [_detailHash] 用不同盐，避免「有开襟的角色刚好也是
/// 全包」这种撞车——两个特征在同一批角色上强相关会白白损失多样性。
int _coverHash(String name) {
  var h = 0x811C9DC5;
  for (final cu in '$name#cover'.codeUnits) {
    h ^= cu;
    h = (h * 0x01000193) & 0x7FFFFFFF;
  }
  return h;
}

void _drawBody(PixelBuffer b, SkinRecipe r, ui.Color base, ui.Color dark, ui.Color light) {
  final chest = r.color(r.body.chest);
  final side = r.color(r.body.side) ?? base;
  final inner = r.color(r.body.inner);
  final emblem = r.color(r.body.emblem);
  // lower 之前只定义不绘制：模型一旦把胸板/侧条写成 none，下半身就塌成纯色。
  // 默认仍是 dark，老配方外观不变；填了新色就能画出腰腹/战衣分区。
  final lower = r.color(r.body.lower) ?? dark;
  final rampMode = r.shading == 'ramp';
  final bodyRamp = _innerSkinRamp(base, r.outer.rampSteps);

  /// 取某面某列的基础明度：正面/背面用 front/back，侧面用 side。
  double faceLight(bool isBack) => isBack ? FaceLight.back : FaceLight.front;

  // 内层躯干细节：外层敞开时（open / sleeve / outline，实测 169/248 条）
  // 躯干正面中间是镂空的，露出来的内层才是视觉主体。此前所有明暗改造都在
  // 外层，那 67% 角色的胸口其实一直是「一整块平色 + 图案」，没有结构。
  // 这里按角色名哈希三选一，落开襟线 / 纽扣列 / 口袋，只给敞开造型加。
  final gs = r.outer.garmentStyle == 'auto' ? 'panel' : r.outer.garmentStyle;
  final innerDetail = gs == 'open' || gs == 'sleeve' || gs == 'outline';
  final detailSel = innerDetail ? _detailHash(r.name) % 100 : -1;

  void face(int x, int y, bool mirror, bool drawEmblem) {
    if (rampMode) {
      // 色阶模式：同一材质按「列位置」做横向渐变（躯干是圆柱，
      // 中间最亮、两侧渐暗），再按正/背面朝向整体定基调。
      final baseLight = faceLight(mirror);
      for (var row = 0; row < 12; row++) {
        // 垂直结构光照：上沿受光、下沿沉进阴影。
        //
        // 躯干不走 fillShaded（逐格手写），所以那里加的结构光照到这里就断了。
        // 旧版只有横向圆柱渐变，12 行里明度几乎不变——实测躯干正面明度跨度
        // 0.24，手绘中位数 0.64。跨度不够整块就读成「一张彩纸」而不是胸甲。
        // 顶行 +0.275、底行 -0.275，配合拉宽后的色阶能跨 3 档。
        final vBias = (0.5 - row / 11) * 0.40;
        for (var col = 0; col < 8; col++) {
          final cx = mirror ? 7 - col : col;
          // 圆柱受光：中轴亮、两侧暗。以 3.5 为中心的高斯近似。
          final centerBias = 1.0 - ((cx - 3.5).abs() / 3.5) * 0.22;
          final l = baseLight * centerBias + vBias;
          if (cx == 0 || cx == 7) {
            // 侧条：压暗一阶，形成明显轮廓。
            b.set(x + col, y + row, _shadeAt(bodyRamp, l - _bias(0.18)));
          } else if (cx == 1 || cx == 6) {
            // 次外侧：上半身可填 inner，否则压暗。
            if (inner != null && row < 5) {
              b.set(x + col, y + row, _shadeAt(_innerSkinRamp(inner, r.outer.rampSteps), l - _bias(0.06)));
            } else {
              b.set(x + col, y + row, _shadeAt(bodyRamp, l - _bias(0.10)));
            }
          } else {
            // 中央区：上半身主色、下半身 lower 色，各自按明度取阶。
            if (row < 8) {
              b.set(x + col, y + row, _shadeAt(bodyRamp, l));
            } else {
              b.set(x + col, y + row, _shadeAt(_innerSkinRamp(lower, r.outer.rampSteps), l - _bias(0.04)));
            }
          }
        }
      }
    } else {
      b.fill(x, y, 8, 12, base);
      for (var row = 0; row < 12; row++) {
        for (var col = 0; col < 8; col++) {
          final cx = mirror ? 7 - col : col;
          if (cx == 0 || cx == 7) {
            b.set(x + col, y + row, side);
          } else if (cx == 1 || cx == 6) {
            b.set(x + col, y + row, inner != null && row < 5 ? inner : dark);
          } else {
            b.set(x + col, y + row, row < 8 ? base : lower);
          }
        }
      }
    }
    // 纹样铺在底色之上、胸板与徽记之下：胸板是外形轮廓，徽记是最高层。
    final patColor = r.color(r.body.patternColor);
    if (patColor != null) {
      applyPattern(b, x, y, 8, 12, r.body.pattern, patColor, r.body.patternScale,
          mirror: mirror);
    }
    // 上胸板（2 行），两端保留侧条色。
    if (chest != null) {
      if (rampMode) {
        final cRamp = _innerSkinRamp(chest, r.outer.rampSteps);
        // 胸板在躯干最上沿，是受光最强的一处，跟着垂直光照取高位。
        final l = faceLight(mirror) + 0.18;
        for (var row = 0; row < 2; row++) {
          for (var col = 0; col < 8; col++) {
            final cx = mirror ? 7 - col : col;
            // 胸板本身是独立材质，给它自己的色阶；两端留侧条压暗。
            final lv = (cx == 0 || cx == 7) ? l - _bias(0.25) : l + _bias(0.04);
            b.set(x + col, y + row, _shadeAt(cRamp, lv));
          }
        }
      } else {
        b.fill(x, y, 8, 2, chest);
        b.fill(x, y, 1, 2, side);
        b.fill(x + 7, y, 1, 2, side);
      }
    }
    // 内层细节落在图案/胸板之上、徽记之下：徽记是胸口的最高层（计时器），
    // 扣子被它压住是正常的。
    if (detailSel >= 0) {
      final cx = x + (mirror ? 4 : 3);

      void shade(int px, int py, double keep) {
        final c = b.get(px, py);
        if (c == null) return;
        b.set(px, py, PixelBuffer.darken(c, keep));
      }

      if (detailSel < 40) {
        // 开襟：中缝一列压暗到底，读作「两片衣襟」。
        for (var row = 2; row < 11; row++) {
          shade(cx, y + row, 0.74);
        }
      } else if (detailSel < 70) {
        // 纽扣：中缝轻压，每两行一颗扣子。
        //
        // 扣子要能「看见」就得跟底色反着来：浅料上扣子深、深料上扣子亮。
        // 一律压暗的话，黑外套上那颗扣子是黑压黑，等于没画（实测 8 个抽样
        // 里深色角色完全读不出）。
        for (var row = 2; row < 11; row++) {
          shade(cx, y + row, 0.86);
        }
        for (var row = 3; row < 11; row += 2) {
          final c = b.get(cx, y + row);
          if (c == null) continue;
          final argb = c.toARGB32();
          final lum = (0.299 * ((argb >> 16) & 0xFF) +
                  0.587 * ((argb >> 8) & 0xFF) +
                  0.114 * (argb & 0xFF)) /
              255.0;
          b.set(cx, y + row,
              lum < 0.28 ? PixelBuffer.scale(c, 1.85) : PixelBuffer.darken(c, 0.45));
        }
      } else {
        // 口袋：第 7 行两侧各两像素。
        for (final col in const [1, 2, 5, 6]) {
          shade(x + col, y + 7, 0.70);
        }
      }
    }
    // 胸口中央装饰（计时器）：2×2 + 上方 1px 亮色。
    if (drawEmblem && emblem != null) {
      b.fill(x + 3, y + 3, 2, 2, emblem);
      b.set(x + 3, y + 2, light);
    }
  }

  face(20, 20, false, true); // 正面
  face(32, 20, true, false); // 背面镜像

  // 侧面
  for (final sx in [16, 28]) {
    if (rampMode) {
      // 侧面整体压暗（受光最少），并在面内做纵向渐变。
      final sRamp = _innerSkinRamp(side, r.outer.rampSteps);
      for (var row = 0; row < 12; row++) {
        for (var col = 0; col < 4; col++) {
          final t = col / 3; // 0..1
          final l = FaceLight.side + (t - 0.5) * 0.14;
          b.set(sx + col, 20 + row, _shadeAt(sRamp, l));
        }
      }
      if (inner != null) {
        final iRamp = ShadeRamp(inner);
        for (var row = 0; row < 5; row++) {
          for (var col = 1; col < 3; col++) {
            b.set(sx + col, 20 + row, iRamp.forLight(FaceLight.side - 0.02));
          }
        }
      }
      // 下半身：用 lower 材质，压得更暗。
      final lRamp = ShadeRamp(lower);
      for (var row = 5; row < 12; row++) {
        for (var col = 0; col < 4; col++) {
          b.set(sx + col, 20 + row, lRamp.forLight(FaceLight.side - 0.08));
        }
      }
    } else {
      b.fill(sx, 20, 4, 12, side);
      if (inner != null) b.fill(sx + 1, 20, 2, 5, inner);
      b.fill(sx, 25, 4, 7, dark);
    }
  }
  // 躯干顶/底面：ramp 模式按朝向取阶，flat 模式保持旧外观。
  if (rampMode) {
    fillShaded(b, 20, 16, 8, 4, bodyRamp, FaceLight.top,
        gradient: true, gradientAmount: 0.16);
    fillShaded(b, 28, 16, 8, 4, bodyRamp, FaceLight.bottom,
        gradient: true, gradientAmount: 0.16);
  } else {
    b.fill(20, 16, 8, 4, light);
    b.fill(28, 16, 8, 4, dark);
  }
}

/// 手臂：右 front(44,20)/back(52,20)/side(40,20)(48,20)，左 front(36,52)/back(44,52)…
void _drawArms(PixelBuffer b, SkinRecipe r, ui.Color base, ui.Color dark, ui.Color light) {
  final shoulder = r.color(r.arms.shoulder);
  final side = r.color(r.arms.side);
  final wrist = r.color(r.arms.wrist);
  final lower = r.color(r.arms.lower) ?? dark;
  final rampMode = r.shading == 'ramp';
  final armRamp = _innerSkinRamp(base, r.outer.rampSteps);

  void face(int x, int y, bool isSide, double facing) {
    if (rampMode) {
      // 手臂是圆柱：4px 宽做「左暗右亮」两阶渐变，够读出体积又不花。
      for (var row = 0; row < 12; row++) {
        for (var col = 0; col < 4; col++) {
          final t = col / 3; // 0..1
          final l = facing + (t - 0.5) * 0.20;
          b.set(x + col, y + row, _shadeAt(armRamp, l));
        }
      }
    } else {
      b.fill(x, y, 4, 12, base);
    }
    // 纹样贴底铺满整条手臂，肩章 / 袖侧 / 袖口再依次盖上去，
    // 这样「格纹长袖 + 纯色袖口」这类组合能同时表达出来。
    final patColor = r.color(r.arms.patternColor);
    if (patColor != null) {
      applyPattern(b, x, y, 4, 12, r.arms.pattern, patColor, r.arms.patternScale);
    }
    if (shoulder != null) {
      if (rampMode) {
        // 肩章是独立材质：用自己色阶，并按面朝向压一阶（肩部受光略强）。
        fillShaded(b, x, y, 4, 3, ShadeRamp(shoulder), facing + 0.04,
            gradient: true, gradientAmount: 0.16);
      } else {
        b.fill(x, y, 4, 3, shoulder);
      }
    }
    if (isSide && side != null) {
      if (rampMode) {
        // 袖侧条：压暗一阶当轮廓线。
        final sR = _innerSkinRamp(side, r.outer.rampSteps);
        for (var row = 0; row < 12; row++) {
          b.set(x, y + row, sR.forLight(facing - 0.20));
        }
      } else {
        b.fill(x, y, 1, 12, side);
      }
    }
    if (rampMode) {
      fillShaded(b, x, y + 8, 4, 4, ShadeRamp(lower), facing - 0.10,
          gradient: true, gradientAmount: 0.16);
    } else {
      b.fill(x, y + 8, 4, 4, lower);
    }
    if (wrist != null) {
      if (rampMode) {
        fillShaded(b, x + 1, y + 8, 2, 2, ShadeRamp(wrist), facing + 0.06);
      } else {
        b.fill(x + 1, y + 8, 2, 2, wrist);
      }
    }
  }

  // 右臂：正面/背面用各自朝向，侧面压暗（isSide 时的第 1 列由 side 色覆盖）。
  face(44, 20, false, FaceLight.front);
  face(52, 20, true, FaceLight.back);
  face(40, 20, true, FaceLight.side);
  face(48, 20, false, FaceLight.side);
  if (rampMode) {
    fillShaded(b, 44, 16, 4, 4, armRamp, FaceLight.top, gradient: true, gradientAmount: 0.16);
    fillShaded(b, 48, 16, 4, 4, armRamp, FaceLight.bottom, gradient: true, gradientAmount: 0.16);
  } else {
    b.fill(44, 16, 4, 4, light);
    b.fill(48, 16, 4, 4, dark);
  }
  // 左臂
  face(36, 52, false, FaceLight.front);
  face(44, 52, true, FaceLight.back);
  face(32, 52, true, FaceLight.side);
  face(40, 52, false, FaceLight.side);
  if (rampMode) {
    fillShaded(b, 36, 48, 4, 4, armRamp, FaceLight.top, gradient: true, gradientAmount: 0.16);
    fillShaded(b, 40, 48, 4, 4, armRamp, FaceLight.bottom, gradient: true, gradientAmount: 0.16);
  } else {
    b.fill(36, 48, 4, 4, light);
    b.fill(40, 48, 4, 4, dark);
  }
}

/// 腿：右 front(4,20)/back(12,20)/side(0,20)(8,20)，左 front(20,52)/back(28,52)…
void _drawLegs(PixelBuffer b, SkinRecipe r, ui.Color base, ui.Color dark, ui.Color light) {
  final center = r.color(r.legs.center);
  final side = r.color(r.legs.side);
  final boot = r.color(r.legs.boot) ?? dark;
  final trunks = r.color(r.legs.trunks);
  final belt = r.color(r.legs.belt);
  final rampMode = r.shading == 'ramp';
  final legRamp = _innerSkinRamp(base, r.outer.rampSteps);

  void face(int x, int y, bool isSide, double facing) {
    if (rampMode) {
      for (var row = 0; row < 12; row++) {
        for (var col = 0; col < 4; col++) {
          final t = col / 3;
          final l = facing + (t - 0.5) * 0.20;
          b.set(x + col, y + row, _shadeAt(legRamp, l));
        }
      }
    } else {
      b.fill(x, y, 4, 12, base);
    }
    // 与手臂同理：纹样在下，中央竖条 / 侧条 / 短裤 / 腰带 / 靴子依次覆盖。
    final patColor = r.color(r.legs.patternColor);
    if (patColor != null) {
      applyPattern(b, x, y, 4, 12, r.legs.pattern, patColor, r.legs.patternScale);
    }
    if (center != null) {
      if (rampMode) {
        // 中央竖条：用自己色阶，上段（大腿）压暗一阶做出深浅对比。
        final cR = _innerSkinRamp(center, r.outer.rampSteps);
        for (var row = 0; row < 12; row++) {
          for (var col = 1; col < 3; col++) {
            final lv = row < 4 ? facing - 0.16 : facing - 0.02;
            b.set(x + col, y + row, _shadeAt(cR, lv));
          }
        }
      } else {
        b.fill(x + 1, y, 2, 12, center);
        b.fill(x + 1, y, 2, 4, PixelBuffer.darken(center));
      }
    }
    if (isSide && side != null) {
      if (rampMode) {
        final sR = _innerSkinRamp(side, r.outer.rampSteps);
        for (var row = 0; row < 12; row++) {
          b.set(x, y + row, sR.forLight(facing - 0.20));
        }
      } else {
        b.fill(x, y, 1, 12, side);
      }
    }
    // 短裤 + 腰带放在靴子之前：超人、骑士这类角色靠这两条区分内外层。
    if (trunks != null) {
      if (rampMode) {
        fillShaded(b, x, y, 4, 2, ShadeRamp(trunks), facing + 0.02);
      } else {
        b.fill(x, y, 4, 2, trunks);
      }
    }
    if (belt != null) {
      if (rampMode) {
        fillShaded(b, x, y + 2, 4, 1, ShadeRamp(belt), facing + 0.08);
      } else {
        b.fill(x, y + 2, 4, 1, belt);
      }
    }
    if (rampMode) {
      // 靴子：底部最暗，做出「落地」的重量感。
      final bR = ShadeRamp(boot);
      for (var row = 0; row < 2; row++) {
        for (var col = 0; col < 4; col++) {
          b.set(x + col, y + 10 + row, bR.forLight(facing - 0.12 - row * 0.06));
        }
      }
    } else {
      b.fill(x, y + 10, 4, 2, boot);
    }
  }

  // 右腿
  face(4, 20, false, FaceLight.front);
  face(12, 20, true, FaceLight.back);
  face(0, 20, true, FaceLight.side);
  face(8, 20, false, FaceLight.side);
  if (rampMode) {
    fillShaded(b, 4, 16, 4, 4, legRamp, FaceLight.top, gradient: true, gradientAmount: 0.16);
    fillShaded(b, 8, 16, 4, 4, legRamp, FaceLight.bottom, gradient: true, gradientAmount: 0.16);
  } else {
    b.fill(4, 16, 4, 4, light);
    b.fill(8, 16, 4, 4, dark);
  }
  // 左腿
  face(20, 52, false, FaceLight.front);
  face(28, 52, true, FaceLight.back);
  face(16, 52, true, FaceLight.side);
  face(24, 52, false, FaceLight.side);
  if (rampMode) {
    fillShaded(b, 20, 48, 4, 4, legRamp, FaceLight.top, gradient: true, gradientAmount: 0.16);
    fillShaded(b, 24, 48, 4, 4, legRamp, FaceLight.bottom, gradient: true, gradientAmount: 0.16);
  } else {
    b.fill(20, 48, 4, 4, light);
    b.fill(24, 48, 4, 4, dark);
  }
}


