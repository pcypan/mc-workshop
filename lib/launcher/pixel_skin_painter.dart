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

  _drawHead(b, r, base, dark, light, trim);
  _drawBody(b, r, base, dark, light);
  _drawArms(b, r, base, dark, light);
  _drawLegs(b, r, base, dark, light);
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
      // 头发：顶/底/背全铺，两侧各 2 列，正面只留额头 3 行刘海（露出眼睛）。
      b.fill(f.topX, f.y, f.w, f.d, hat);
      b.fill(f.topX + f.w, f.y, f.w, f.d, hat);
      b.fill(f.backX, f.sideY, f.w, f.h, hat);
      b.fill(f.x, f.sideY, 2, f.h, hat);
      b.fill(f.leftX + f.d - 2, f.sideY, 2, f.h, hat);
      b.fill(f.frontX, f.sideY, f.w, 3, hat);
      if (trim != null) b.fill(f.frontX, f.sideY + 3, f.w, 1, trim);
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
    _faces('body').fillAll(b, jacket);
  }

  // —— 袖子（双臂外层）与裤腿（双腿外层）——
  final sleeves = r.color(o.sleeves);
  if (sleeves != null && o.sleeves != 'none') {
    _faces('rightArm').fillAll(b, sleeves);
    _faces('leftArm').fillAll(b, sleeves);
  }
  final pants = r.color(o.pants);
  if (pants != null && o.pants != 'none') {
    _faces('rightLeg').fillAll(b, pants);
    _faces('leftLeg').fillAll(b, pants);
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
/// outside (12,1) 10×16（别人看到的面）、inside (1,1) 10×16、
/// top (1,0) 10×1、bottom (11,0) 10×1、左右各 1×16 边条。
/// 其余像素保持全透明——这是原版披风模板的实际布局。
Future<Uint8List> paintCape(SkinRecipe r) async {
  final c = r.cape;
  final b = PixelBuffer(64, 32);
  final base = r.color(c.base) ?? const ui.Color(0xFFC4182C);
  final trim = r.color(c.trim) ?? const ui.Color(0xFF141418);
  final emblem = r.color(c.emblem);

  // 两个大面（外面 + 内面）。
  for (final x0 in [1, 12]) {
    b.fill(x0, 1, 10, 16, base);
  }
  // 四条边条。
  b.fill(1, 0, 10, 1, trim);
  b.fill(11, 0, 10, 1, trim);
  b.fill(0, 1, 1, 16, trim);
  b.fill(11, 1, 1, 16, trim);

  // 图案：只画在 outside 面（x 12..21），因为只有这面别人看得见。
  if (c.style == 'border' || c.style == 'emblem') {
    for (var i = 0; i < 10; i++) {
      b.set(12 + i, 1, trim);
      b.set(12 + i, 16, trim);
    }
  }
  if (c.style == 'emblem' && emblem != null) {
    // 中央 4×5 菱形徽记（超人 S 那种居中标识的抽象版）。
    for (var row = 0; row < 5; row++) {
      final half = row == 0 || row == 4 ? 0 : (row == 1 || row == 3 ? 1 : 2);
      for (var col = 2 - half; col <= 2 + half; col++) {
        b.set(12 + col, 6 + row, emblem);
      }
    }
  }
  return b.toPng();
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

void _drawEyes(PixelBuffer b, String style, ui.Color eye, ui.Color trim) {
  if (style == 'none') return;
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
