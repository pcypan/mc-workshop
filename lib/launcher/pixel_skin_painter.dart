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

  /// 编码为 PNG 字节。
  Future<Uint8List> toPng() async {
    final completer = Completer<ui.Image>();
    ui.decodeImageFromPixels(
      _data,
      size,
      height,
      ui.PixelFormat.rgba8888,
      completer.complete,
    );
    final image = await completer.future;
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    if (data == null) throw StateError('PNG 编码失败');
    return Uint8List.sublistView(data);
  }
}

/// 按配方绘制一张 64×64 皮肤 PNG。
Future<Uint8List> paintPixelSkin(SkinRecipe r) async {
  final b = PixelBuffer();
  final base = r.color(r.head.base) ?? const ui.Color(0xFFC8CCD4);
  final dark = r.color('dark') ?? const ui.Color(0xFF969CA6);
  final light = r.color('light') ?? const ui.Color(0xFFE4E7EC);
  final trim = r.color('trim') ?? const ui.Color(0xFF141418);

  // 头 / 躯干 / 四肢必须有各自的底色：head.base 通常是肤色，body.base 才是衣服色。
  // 曾经把 head.base 当全图兜底色传给四个绘制函数，导致配方里的 body/arms/legs
  // .base 完全失效——角色无论穿什么都是肤色底，看起来像没穿衣服。
  // 旧配方没写这三个字段时仍回落到 head.base，像素输出与旧版一致。
  final bodyBase = r.color(r.body.base) ?? base;
  final armsBase = r.color(r.arms.base) ?? base;
  final legsBase = r.color(r.legs.base) ?? base;

  _drawHead(b, r, base, dark, light, trim);
  _drawBody(b, r, bodyBase, dark, light);
  _drawArms(b, r, armsBase, dark, light);
  _drawLegs(b, r, legsBase, dark, light);
  _drawOuter(b, r);

  return b.toPng();
}

/// 一个身体部位的六面展开坐标（由块起点 + 宽 w + 深 d + 高 h 推出）。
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

/// 画一件外层衣物：整块铺主色，左右侧面压暗一阶，正背下摆再压暗一阶。
///
/// 原来的 fillAll 把外层涂成一块死板纯色，远景看不出体积；模型因此也几乎
/// 不用 jacket/sleeves/pants 三个字段（20 条基线里使用率 1/1/0）。
/// 这里只在外层 UV 上加两阶明暗，不动落位，内层接缝仍由透明区透出来。
void _fillGarment(PixelBuffer b, String part, ui.Color color) {
  final f = _faces(part);
  f.fillAll(b, color);
  final side = PixelBuffer.darken(color, 0.78);
  final hem = PixelBuffer.darken(color, 0.68);
  // 左右侧面压暗一阶：和正背拉开明度，形成圆柱体积感。
  b.fill(f.x, f.sideY, f.d, f.h, side);
  b.fill(f.leftX, f.sideY, f.d, f.h, side);
  // 正背下摆再压暗一阶：衣摆 / 袖口 / 裤脚的位置。
  b.fill(f.frontX, f.sideY + f.h - 2, f.w, 2, hem);
  b.fill(f.backX, f.sideY + f.h - 2, f.w, 2, hem);
}

/// 画外层配件。没有配件时一个像素都不写，外层保持全透明（露出内层）。
void _drawOuter(PixelBuffer b, SkinRecipe r) {
  final o = r.outer;

  // —— 帽子 / 头发 ——
  final hat = r.color(o.hat);
  if (hat != null && o.hat != 'none') {
    final f = _faces('head');
    final trim = r.color(o.hatTrim);
    final style = o.hatStyle;

    if (style == 'hair') {
      // 头发：顶/底/背全铺，两侧各 2 列，正面只留 1 行发际线。
      //
      // 刘海行数是被眉毛位置倒逼出来的：外层贴图在预览与游戏里都比内层大一圈
      // （预览按 6:5 放大，实际模型约 3%），所以外层 2 行会吃掉内层 2.4 行——
      // 正好把第 10 行的眉毛削掉一半，脸又变成两个眼点。1 行只盖到内层 1.2 行，
      // 眉毛完整露出，脸才立得住。
      b.fill(f.topX, f.y, f.w, f.d, hat);
      b.fill(f.topX + f.w, f.y, f.w, f.d, hat);
      b.fill(f.backX, f.sideY, f.w, f.h, hat);
      b.fill(f.x, f.sideY, 2, f.h, hat);
      b.fill(f.leftX + f.d - 2, f.sideY, 2, f.h, hat);
      b.fill(f.frontX, f.sideY, f.w, 1, hat);
    } else if (style == 'cap') {
      // 鸭舌帽：顶面 + 两侧/背面各上 4 行 + 正面上 2 行 + 帽檐。
      b.fill(f.topX, f.y, f.w, f.d, hat);
      b.fill(f.x, f.sideY, 2, 4, hat);
      b.fill(f.leftX + f.d - 2, f.sideY, 2, 4, hat);
      b.fill(f.backX, f.sideY, f.w, 4, hat);
      b.fill(f.frontX, f.sideY, f.w, 2, hat);
      if (trim != null) b.fill(f.frontX, f.sideY + 2, f.w, 1, trim);
    } else {
      // helmet（默认）：六面全铺，正面挖出眼睛窗口让内层眼睛可见。
      f.fillAll(b, hat);
      _clearRect(b, f.frontX + 1, f.sideY + 3, 2, 2);
      _clearRect(b, f.frontX + 5, f.sideY + 3, 2, 2);
      if (trim != null) b.fill(f.frontX, f.sideY + 7, f.w, 1, trim);
    }
  }

  // —— 夹克（身体外层）——
  final jacket = r.color(o.jacket);
  if (jacket != null && o.jacket != 'none') {
    _fillGarment(b, 'body', jacket);
  }

  // —— 袖子（双臂外层）与裤腿（双腿外层）——
  final sleeves = r.color(o.sleeves);
  if (sleeves != null && o.sleeves != 'none') {
    _fillGarment(b, 'rightArm', sleeves);
    _fillGarment(b, 'leftArm', sleeves);
  }
  final pants = r.color(o.pants);
  if (pants != null && o.pants != 'none') {
    _fillGarment(b, 'rightLeg', pants);
    _fillGarment(b, 'leftLeg', pants);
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
  final cuffs = r.color(o.cuffs);
  if (cuffs != null && o.cuffs != 'none') {
    for (final key in ['rightArm', 'leftArm']) {
      final f = _faces(key);
      b.fill(f.frontX, f.sideY + f.h - 2, f.w, 2, cuffs);
      b.fill(f.backX, f.sideY + f.h - 2, f.w, 2, cuffs);
      b.fill(f.x, f.sideY + f.h - 2, f.d, 2, cuffs);
      b.fill(f.leftX, f.sideY + f.h - 2, f.d, 2, cuffs);
    }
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

  // 两个大面（outside 外面 + inside 内面）都填主色。
  for (final x0 in [1, 12]) {
    b.fill(x0, 1, 10, 16, base);
  }
  // 四条边条：top(1,0) / bottom(11,0) / left(0,1) / right(11,1)。
  b.fill(1, 0, 10, 1, trim);
  b.fill(11, 0, 10, 1, trim);
  b.fill(0, 1, 1, 16, trim);
  b.fill(11, 1, 1, 16, trim);

  // 图案只画在 outside 面（x 1..10），这面才是别人看到的。
  if (c.style == 'border' || c.style == 'emblem') {
    for (var i = 0; i < 10; i++) {
      b.set(1 + i, 1, trim);
      b.set(1 + i, 16, trim);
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
      for (var col = -half; col <= half; col++) {
        b.set(5 + col, 5 + row, emblem);
      }
    }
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

  // —— 正面 (8,8) ——
  b.fill(8, 8, 8, 8, base);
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
  _drawEyes(b, r.head.eyeStyle, eye, trim);
  b.fill(8, 14, 8, 2, jaw);
  // 面部细节必须画在 jaw 之后：嘴在 14 行、胡须盖 13–15 行，
  // 先画会被下巴底色抹掉。默认全部 'none'，旧配方像素输出不变。
  _drawFaceDetails(b, r, light);

  // —— 背面 (24,8) ——
  b.fill(24, 8, 8, 8, base);
  if (crest != null) {
    for (var j = 0; j < 8; j++) {
      b.set(27, 8 + j, crest);
      b.set(28, 8 + j, crest);
    }
  }
  b.fill(24, 14, 8, 2, jaw);

  // —— 左右侧 (0,8) (16,8) ——
  for (final sx in [0, 16]) {
    b.fill(sx, 8, 8, 8, base);
    if (crest != null) {
      for (var j = 0; j < 8; j++) {
        b.set(sx + 1, 8 + j, crest);
      }
    }
    b.fill(sx, 14, 8, 2, jaw);
  }

  // —— 顶(8,0) / 底(16,0) ——
  b.fill(8, 0, 8, 8, light);
  if (crest != null) {
    for (var i = 0; i < 8; i++) {
      b.set(8 + i, 3, crest);
      b.set(8 + i, 4, crest);
    }
  }
  b.fill(16, 0, 8, 8, dark);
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
void _drawFaceDetails(PixelBuffer b, SkinRecipe r, ui.Color light) {
  final h = r.head;

  // 眉毛：压在眼睛上沿，各 2px，中间留出鼻梁。
  final brow = r.color(h.brow);
  if (brow != null) {
    b.fill(9, 10, 2, 1, brow);
    b.fill(13, 10, 2, 1, brow);
  }

  // 腮红：两颊最外侧各 1px，压在眼睛下缘。
  final blush = r.color(h.blush);
  if (blush != null) {
    b.set(8, 12, blush);
    b.set(15, 12, blush);
  }

  // 鼻影：脸中轴下方 2px，位置略低于双眼。
  final nose = r.color(h.nose);
  if (nose != null) b.fill(11, 13, 2, 1, nose);

  // 伤疤：左脸颊一条斜痕（col 10 → 9 → 10），跨过眼睛下缘。
  final scar = r.color(h.scar);
  if (scar != null) {
    b.set(10, 12, scar);
    b.set(9, 13, scar);
    b.set(10, 14, scar);
  }

  // 胡须：下半张脸铺色（只占 2 行，留出第 13 行给鼻子），嘴稍后重画。
  final beard = r.color(h.beard);
  if (beard != null) b.fill(8, 14, 8, 2, beard);

  // 嘴：最后画，任何样式都不会被下巴/胡须盖住。
  final mouth = r.color(h.mouth);
  if (mouth == null) return;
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

void _drawEyes(PixelBuffer b, String style, ui.Color eye, ui.Color trim) {  if (style == 'none') return;
  if (style == 'visor') {
    b.fill(9, 11, 6, 2, eye);
    b.fill(9, 10, 6, 1, trim);
    return;
  }
  if (style == 'narrow') {
    for (final ex0 in [1, 5]) {
      b.fill(8 + ex0, 11, 2, 1, eye);
      b.fill(8 + ex0, 10, 2, 1, trim);
    }
    return;
  }
  // oval：迪迦式黄色椭圆眼 + 深色上轮廓（cols 1-2 / 5-6, rows 3-4）。
  for (final ex0 in [1, 5]) {
    b.fill(8 + ex0, 11, 2, 2, eye);
    b.set(8 + ex0, 10, trim);
    b.set(8 + ex0 + 1, 10, trim);
  }
}

/// 身体 8×12×4：front(20,20) back(32,20) right(16,20) left(28,20) top(20,16) bottom(28,16)
void _drawBody(PixelBuffer b, SkinRecipe r, ui.Color base, ui.Color dark, ui.Color light) {
  final chest = r.color(r.body.chest);
  final side = r.color(r.body.side) ?? base;
  final inner = r.color(r.body.inner);
  final emblem = r.color(r.body.emblem);
  // lower 之前只定义不绘制：模型一旦把胸板/侧条写成 none，下半身就塌成纯色。
  // 默认仍是 dark，老配方外观不变；填了新色就能画出腰腹/战衣分区。
  final lower = r.color(r.body.lower) ?? dark;

  void face(int x, int y, bool mirror, bool drawEmblem) {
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
    // 纹样铺在底色之上、胸板与徽记之下：胸板是外形轮廓，徽记是最高层。
    final patColor = r.color(r.body.patternColor);
    if (patColor != null) {
      applyPattern(b, x, y, 8, 12, r.body.pattern, patColor, r.body.patternScale,
          mirror: mirror);
    }
    // 上胸板（2 行），两端保留侧条色。
    if (chest != null) {
      b.fill(x, y, 8, 2, chest);
      b.fill(x, y, 1, 2, side);
      b.fill(x + 7, y, 1, 2, side);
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
    b.fill(sx, 20, 4, 12, side);
    if (inner != null) b.fill(sx + 1, 20, 2, 5, inner);
    b.fill(sx, 25, 4, 7, dark);
  }
  b.fill(20, 16, 8, 4, light);
  b.fill(28, 16, 8, 4, dark);
}

/// 手臂：右 front(44,20)/back(52,20)/side(40,20)(48,20)，左 front(36,52)/back(44,52)…
void _drawArms(PixelBuffer b, SkinRecipe r, ui.Color base, ui.Color dark, ui.Color light) {
  final shoulder = r.color(r.arms.shoulder);
  final side = r.color(r.arms.side);
  final wrist = r.color(r.arms.wrist);
  final lower = r.color(r.arms.lower) ?? dark;

  void face(int x, int y, bool isSide) {
    b.fill(x, y, 4, 12, base);
    // 纹样贴底铺满整条手臂，肩章 / 袖侧 / 袖口再依次盖上去，
    // 这样「格纹长袖 + 纯色袖口」这类组合能同时表达出来。
    final patColor = r.color(r.arms.patternColor);
    if (patColor != null) {
      applyPattern(b, x, y, 4, 12, r.arms.pattern, patColor, r.arms.patternScale);
    }
    if (shoulder != null) b.fill(x, y, 4, 3, shoulder);
    if (isSide && side != null) b.fill(x, y, 1, 12, side);
    b.fill(x, y + 8, 4, 4, lower);
    if (wrist != null) b.fill(x + 1, y + 8, 2, 2, wrist);
  }

  // 右臂
  face(44, 20, false);
  face(52, 20, true);
  face(40, 20, true);
  face(48, 20, false);
  b.fill(44, 16, 4, 4, light);
  b.fill(48, 16, 4, 4, dark);
  // 左臂
  face(36, 52, false);
  face(44, 52, true);
  face(32, 52, true);
  face(40, 52, false);
  b.fill(36, 48, 4, 4, light);
  b.fill(40, 48, 4, 4, dark);
}

/// 腿：右 front(4,20)/back(12,20)/side(0,20)(8,20)，左 front(20,52)/back(28,52)…
void _drawLegs(PixelBuffer b, SkinRecipe r, ui.Color base, ui.Color dark, ui.Color light) {
  final center = r.color(r.legs.center);
  final side = r.color(r.legs.side);
  final boot = r.color(r.legs.boot) ?? dark;
  final trunks = r.color(r.legs.trunks);
  final belt = r.color(r.legs.belt);

  void face(int x, int y, bool isSide) {
    b.fill(x, y, 4, 12, base);
    // 与手臂同理：纹样在下，中央竖条 / 侧条 / 短裤 / 腰带 / 靴子依次覆盖。
    final patColor = r.color(r.legs.patternColor);
    if (patColor != null) {
      applyPattern(b, x, y, 4, 12, r.legs.pattern, patColor, r.legs.patternScale);
    }
    if (center != null) {
      b.fill(x + 1, y, 2, 12, center);
      b.fill(x + 1, y, 2, 4, PixelBuffer.darken(center));
    }
    if (isSide && side != null) b.fill(x, y, 1, 12, side);
    // 短裤 + 腰带放在靴子之前：超人、骑士这类角色靠这两条区分内外层。
    if (trunks != null) b.fill(x, y, 4, 2, trunks);
    if (belt != null) b.fill(x, y + 2, 4, 1, belt);
    b.fill(x, y + 10, 4, 2, boot);
  }

  // 右腿
  face(4, 20, false);
  face(12, 20, true);
  face(0, 20, true);
  face(8, 20, false);
  b.fill(4, 16, 4, 4, light);
  b.fill(8, 16, 4, 4, dark);
  // 左腿
  face(20, 52, false);
  face(28, 52, true);
  face(16, 52, true);
  face(24, 52, false);
  b.fill(20, 48, 4, 4, light);
  b.fill(24, 48, 4, 4, dark);
}
