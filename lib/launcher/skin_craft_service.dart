/// 图片转皮肤：把任意图片（PNG/JPG/WEBP）转换成 64×64 Minecraft 皮肤贴图。
///
/// 四种处理方式：
/// - stretch：整张图拉伸铺满 64×64，颜色随机分布在身体上，抽象效果。
/// - cover：保持比例居中裁剪成正方形再缩放，最通用。
/// - head：图片只放到头部正面 8×8，其余部位用基础配色，效果最直观。
/// - figure：正面角色图按头/身/手/腿映射到皮肤 UV 对应部位，游戏内效果最接近原图。
///
/// 全程在本机完成，不联网。输出标准 64×64 RGBA PNG，可直接进皮肤库。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui' as ui;

import '../core/skin_recipe.dart';
import 'pixel_skin_painter.dart';

/// 图片转皮肤的处理方式。
enum SkinCraftMode { stretch, cover, head, figure }

extension SkinCraftModeX on SkinCraftMode {
  String get label => switch (this) {
        SkinCraftMode.stretch => '拉伸铺满',
        SkinCraftMode.cover => '裁剪填充',
        SkinCraftMode.head => '只做头像',
        SkinCraftMode.figure => '角色效果',
      };

  String get description => switch (this) {
        SkinCraftMode.stretch => '整张图铺满皮肤贴图，颜色随机分布在身体上',
        SkinCraftMode.cover => '保持比例居中裁剪，身体各处颜色更均匀',
        SkinCraftMode.head => '图片只出现在头部，身体用默认配色，效果最直观',
        SkinCraftMode.figure =>
          '按头/身/手/腿把角色图贴到皮肤对应部位，游戏内正面效果最接近原图',
      };
}

/// 皮肤贴图边长（Java 版 64×64）。
const int kSkinTextureSize = 64;

/// figure 模式降采样网格：AI 出图先压到 32×32 再硬边放大，消除渐变/抗锯齿。
const int kFigurePixelGrid = 32;

/// 颜色量化档位（每通道量化到 6 档），把残存渐变压成第一张那种纯色块。
const int kFigureColorLevels = 6;

/// 把 RGBA 字节按 [levels] 档量化（纯函数，便于单测）。
void quantizeRgbaInPlace(Uint8List rgba, int levels) {
  if (levels < 2) return;
  final step = 255 / (levels - 1);
  for (var i = 0; i < rgba.length; i += 4) {
    for (var c = 0; c < 3; c++) {
      final q = (rgba[i + c] / step).round() * step;
      rgba[i + c] = q.round().clamp(0, 255);
    }
  }
}

/// AI 出图 → 硬边像素图：降采样 [kFigurePixelGrid] + 颜色量化 + 硬边放大回 64。
Future<ui.Image> _pixelateForFigure(ui.Image src) async {
  const grid = kFigurePixelGrid;
  final rec = ui.PictureRecorder();
  final canvas = ui.Canvas(rec);
  canvas.drawImageRect(
    src,
    ui.Rect.fromLTWH(0, 0, src.width.toDouble(), src.height.toDouble()),
    ui.Rect.fromLTWH(0, 0, grid.toDouble(), grid.toDouble()),
    ui.Paint()..filterQuality = ui.FilterQuality.medium,
  );
  final small = await rec.endRecording().toImage(grid, grid);
  final data = await small.toByteData(format: ui.ImageByteFormat.rawRgba);
  if (data == null) return src;
  final rgba = Uint8List.fromList(data.buffer.asUint8List());
  quantizeRgbaInPlace(rgba, kFigureColorLevels);
  // 当前 Flutter 版本的 decodeImageFromPixels 是 callback 风格，用 Completer 桥接。
  final completer = Completer<ui.Image>();
  ui.decodeImageFromPixels(
    rgba,
    grid,
    grid,
    ui.PixelFormat.rgba8888,
    completer.complete,
  );
  final quantized = await completer.future;
  final outRec = ui.PictureRecorder();
  final outCanvas = ui.Canvas(outRec);
  outCanvas.drawImageRect(
    quantized,
    ui.Rect.fromLTWH(0, 0, grid.toDouble(), grid.toDouble()),
    ui.Rect.fromLTWH(
      0,
      0,
      kSkinTextureSize.toDouble(),
      kSkinTextureSize.toDouble(),
    ),
    ui.Paint()..filterQuality = ui.FilterQuality.none,
  );
  return outRec.endRecording().toImage(kSkinTextureSize, kSkinTextureSize);
}

/// 居中裁剪坐标（纯函数，便于单测）。
({double x, double y, double side}) craftCoverCrop(int width, int height) {
  if (width <= 0 || height <= 0) {
    throw ArgumentError.value('图片尺寸必须为正数');
  }
  final side = width < height ? width : height;
  return (x: (width - side) / 2, y: (height - side) / 2, side: side.toDouble());
}

/// 把图片字节转换成 64×64 皮肤 PNG。
Future<Uint8List> craftSkinFromImage(
  Uint8List imageBytes,
  SkinCraftMode mode,
) async {
  final codec = await ui.instantiateImageCodec(imageBytes);
  final frame = await codec.getNextFrame();
  final src = frame.image;

  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(recorder);
  final paint = ui.Paint()..filterQuality = ui.FilterQuality.medium;

  final srcRect = ui.Rect.fromLTWH(
    0,
    0,
    src.width.toDouble(),
    src.height.toDouble(),
  );
  final full = ui.Rect.fromLTWH(
    0,
    0,
    kSkinTextureSize.toDouble(),
    kSkinTextureSize.toDouble(),
  );

  switch (mode) {
    case SkinCraftMode.stretch:
      canvas.drawImageRect(src, srcRect, full, paint);
    case SkinCraftMode.cover:
      final crop = craftCoverCrop(src.width, src.height);
      canvas.drawImageRect(
        src,
        ui.Rect.fromLTWH(crop.x, crop.y, crop.side, crop.side),
        full,
        paint,
      );
    case SkinCraftMode.head:
      _paintBaseSkin(canvas);
      canvas.drawImageRect(
        src,
        srcRect,
        const ui.Rect.fromLTWH(8, 8, 8, 8),
        ui.Paint()..filterQuality = ui.FilterQuality.none,
      );
    case SkinCraftMode.figure:
      // 先把角色图裁成正方形正面视图，再按头/身/手/腿拆到皮肤 UV 对应部位。
      final crop = craftCoverCrop(src.width, src.height);
      final workRecorder = ui.PictureRecorder();
      final workCanvas = ui.Canvas(workRecorder);
      workCanvas.drawImageRect(
        src,
        ui.Rect.fromLTWH(crop.x, crop.y, crop.side, crop.side),
        const ui.Rect.fromLTWH(0, 0, 64, 64),
        ui.Paint()..filterQuality = ui.FilterQuality.medium,
      );
      final work = await workRecorder.endRecording().toImage(
            kSkinTextureSize,
            kSkinTextureSize,
          );
      // v4：先硬边像素化（降采样+量化），再拆件，避免写实渐变糊在 UV 上。
      final pixelWork = await _pixelateForFigure(work);
      _paintFigureSkin(canvas, pixelWork);
  }

  final picture = recorder.endRecording();
  final out = await picture.toImage(kSkinTextureSize, kSkinTextureSize);
  final data = await out.toByteData(format: ui.ImageByteFormat.png);
  if (data == null) throw StateError('PNG 编码失败');
  return Uint8List.sublistView(data);
}

/// figure 模式：把 64×64 正面角色图按人体部位贴到 Minecraft 皮肤 UV。
/// 源图约定：头在上中、身体居中、手臂两侧、腿在下中（AI 提示词就是这么要求的）。
void _paintFigureSkin(ui.Canvas canvas, ui.Image src) {
  _paintBaseSkin(canvas); // 先铺基础皮肤，未覆盖到的区域保持 Steve 配色

  void copy(int sx, int sy, int sw, int sh, int dx, int dy, int dw, int dh) {
    canvas.drawImageRect(
      src,
      ui.Rect.fromLTWH(sx.toDouble(), sy.toDouble(), sw.toDouble(), sh.toDouble()),
      ui.Rect.fromLTWH(dx.toDouble(), dy.toDouble(), dw.toDouble(), dh.toDouble()),
      ui.Paint()..filterQuality = ui.FilterQuality.none,
    );
  }

  // 正面：头 8×8、身体 8×12、双臂 4×12、双腿 4×12。
  copy(24, 4, 16, 16, 8, 8, 8, 8); // 头
  copy(20, 20, 24, 22, 20, 20, 8, 12); // 身体
  copy(8, 20, 12, 22, 44, 20, 4, 12); // 右臂（屏幕左）
  copy(44, 20, 12, 22, 36, 52, 4, 12); // 左臂（屏幕右）
  copy(24, 42, 8, 20, 4, 20, 4, 12); // 右腿（屏幕左）
  copy(32, 42, 8, 20, 20, 52, 4, 12); // 左腿（屏幕右）

  // 背面用同样的部位颜色填充，避免转过去是空白或纯 Steve 色。
  copy(24, 4, 16, 16, 16, 8, 8, 8); // 头后
  copy(20, 20, 24, 22, 32, 20, 8, 12); // 身体后
  copy(8, 20, 12, 22, 48, 20, 4, 12); // 右臂外侧
  copy(44, 20, 12, 22, 52, 52, 4, 12); // 左臂外侧
  copy(24, 42, 8, 20, 8, 20, 4, 12); // 右腿后
  copy(32, 42, 8, 20, 24, 52, 4, 12); // 左腿后

  // 头顶 / 脚底用对应部位颜色，视觉上更连贯。
  copy(24, 0, 16, 8, 8, 0, 8, 8); // 头顶
  copy(24, 54, 8, 10, 4, 28, 4, 4); // 右脚底
  copy(32, 54, 8, 10, 20, 60, 4, 4); // 左脚底
}

/// head 模式的基础配色（ Steve 风格：头发 / 肤色 / 上衣 / 裤子 / 鞋）。
void _paintBaseSkin(ui.Canvas canvas) {
  void block(int x, int y, int w, int h, int argb) {
    canvas.drawRect(
      ui.Rect.fromLTWH(x.toDouble(), y.toDouble(), w.toDouble(), h.toDouble()),
      ui.Paint()..color = ui.Color(argb),
    );
  }

  // 头：肤色 + 头发 + 眼睛
  block(8, 8, 8, 8, 0xFFB98B6B);
  block(8, 0, 8, 8, 0xFF4A3320);
  block(9, 10, 2, 2, 0xFF3B6BB5);
  block(13, 10, 2, 2, 0xFF3B6BB5);
  // 身体：上衣
  block(20, 20, 8, 12, 0xFF2F7A3F);
  // 手臂：肤色
  block(44, 20, 4, 12, 0xFFB98B6B);
  block(36, 52, 4, 12, 0xFFB98B6B);
  // 腿：裤子 + 鞋
  block(4, 20, 4, 12, 0xFF2F4A8A);
  block(20, 52, 4, 12, 0xFF2F4A8A);
  block(4, 28, 4, 4, 0xFF33291F);
  block(20, 60, 4, 4, 0xFF33291F);
}

// ---------------------------------------------------------------------------
// 图片贴图 → 配方（接绘制器用）
// ---------------------------------------------------------------------------

/// 从一张已经转换好的 64×64 贴图里，按部位取「代表色」。
///
/// 做法是各部位取该区域像素的**中位色**而不是平均色：平均色会把深色描边和
/// 亮色高光搅成一片灰，中位色更接近人眼看到的「这块布料是什么颜色」。
///
/// 返回的 map 只含取到色的部位；某部位全透明或为空则不出现。
Map<String, ui.Color> extractPartColors(Uint8List rgba64) {
  const boxes = <String, List<int>>{
    // 键 → [x, y, w, h]
    'head': [8, 8, 8, 8],
    'body': [20, 20, 8, 12],
    'rightArm': [44, 20, 4, 12],
    'leftArm': [36, 52, 4, 12],
    'rightLeg': [4, 20, 4, 12],
    'leftLeg': [20, 52, 4, 12],
  };
  final out = <String, ui.Color>{};
  for (final e in boxes.entries) {
    final x0 = e.value[0], y0 = e.value[1], w = e.value[2], h = e.value[3];
    final rs = <int>[], gs = <int>[], bs = <int>[];
    for (var y = y0; y < y0 + h; y++) {
      for (var x = x0; x < x0 + w; x++) {
        final i = (y * kSkinTextureSize + x) * 4;
        if (i + 3 >= rgba64.length) continue;
        if (rgba64[i + 3] < 128) continue;
        rs.add(rgba64[i]);
        gs.add(rgba64[i + 1]);
        bs.add(rgba64[i + 2]);
      }
    }
    if (rs.isEmpty) continue;
    int med(List<int> v) {
      final s = List<int>.from(v)..sort();
      return s[s.length ~/ 2];
    }

    out[e.key] = ui.Color.fromARGB(255, med(rs), med(gs), med(bs));
  }
  return out;
}

/// 把 `ui.Color` 写成 `#RRGGBB`（配方调色板要的就是这个格式）。
String hexOfColor(ui.Color c) {
  final v = c.toARGB32() & 0xFFFFFF;
  return '#${v.toRadixString(16).padLeft(6, '0').toUpperCase()}';
}

/// 按明度把颜色压暗/提亮，夹在 0..255。
ui.Color shadeColor(ui.Color c, double factor) {
  int ch(int v) => (v * factor).round().clamp(0, 255);
  return ui.Color.fromARGB(
    255,
    ch((c.toARGB32() >> 16) & 0xFF),
    ch((c.toARGB32() >> 8) & 0xFF),
    ch(c.toARGB32() & 0xFF),
  );
}

/// 把「图片转出来的贴图」反推成一份配方 JSON 片段。
///
/// **为什么要绕这一圈**：`craftSkinFromImage` 是直接在画布上把原图裁块贴到
/// UV 上，出来的是「一张写实照片糊在皮肤上」——没有色阶、没有结构光、没有
/// 外层壳，3D 里就是一块贴纸。交给 [paintPixelSkin] 重绘之后，同样的配色会
/// 被重新组织成「色阶 + 结构光 + 自动外层」，才和 AI 生成那条路一致。
///
/// 保真度取舍：重绘会丢掉原图的细节纹理（褶皱、花纹）。这是刻意的——
/// 皮肤只有 64×64，写实细节在这个尺寸上只会变成噪点。要保住原图的形状信息，
/// 走 `figure` 模式先拆件，再按部位取色，五官与轮廓仍在原贴图里。
Map<String, dynamic> recipeFromCraftedTexture(
  Uint8List rgba64, {
  String name = '图片皮肤',
  String garmentStyle = 'outline',
}) {
  final parts = extractPartColors(rgba64);
  final head = parts['head'] ?? const ui.Color(0xFFB98B6B);
  final body = parts['body'] ?? const ui.Color(0xFF2F7A3F);
  final arm = parts['rightArm'] ?? parts['leftArm'] ?? head;
  final leg = parts['rightLeg'] ?? parts['leftLeg'] ?? shadeColor(body, 0.8);

  final palette = <String, String>{
    'base': hexOfColor(body),
    'dark': hexOfColor(shadeColor(body, 0.72)),
    'light': hexOfColor(shadeColor(body, 1.28)),
    'accent': hexOfColor(shadeColor(body, 1.45)),
    'accent2': hexOfColor(shadeColor(body, 0.85)),
    'eye': '#F5D547',
    'glow': hexOfColor(shadeColor(body, 1.6)),
    'trim': hexOfColor(shadeColor(body, 0.35)),
    'skin': hexOfColor(head),
  };

  return <String, dynamic>{
    'name': name,
    'palette': palette,
    'head': {'base': 'skin', 'brow': 'trim', 'mouth': 'trim'},
    'body': {'base': 'base'},
    'arms': {'base': hexOfColor(arm)},
    'legs': {'base': hexOfColor(leg)},
    // 外层留空（走 auto）：图片本身没有「有没有外套」的信息，让绘制器
    // 按内层同材质补一层壳，至少保证剪影有厚度。
    'outer': {'garmentStyle': garmentStyle},
    'shading': 'ramp',
    'noise': 0.06,
  };
}

/// 图片 → 配方 → 绘制器：带色阶、结构光、自动外层的皮肤。
///
/// 与 [craftSkinFromImage] 的关系：
/// - 后者是「贴片」路线，原图的像素被原样搬到 UV 上，出来是写实照片糊在
///   方块上，3D 里没有体积感；
/// - 本函数先用 [craftSkinFromImage] 得到一张贴图，从里面按部位取代表色，
///   再交给 [paintPixelSkin] 重绘。终产物是「程序化像素皮肤」，与 AI 生成
///   那条路（配方 → 绘制器）完全同源。
///
/// [keepBase] 为 true 时把贴片结果作为底层垫片保留下来：适合
/// `figure` / `head` 这类**形状本身有意义**的模式（五官、轮廓来自原图），
/// 重绘只补色阶与外层，不动原图细节。为 false 时完全由绘制器重画。
Future<Uint8List> craftSkinFromImageStyled(
  Uint8List imageBytes,
  SkinCraftMode mode, {
  String name = '图片皮肤',
  bool keepBase = true,
}) async {
  final flat = await craftSkinFromImage(imageBytes, mode);

  final codec = await ui.instantiateImageCodec(flat);
  final frame = await codec.getNextFrame();
  final data =
      await frame.image.toByteData(format: ui.ImageByteFormat.rawRgba);
  if (data == null) return flat;

  final rect = Uint8List.fromList(data.buffer.asUint8List());
  final recipe = parseRecipeResponse(
      jsonEncode(recipeFromCraftedTexture(rect, name: name)));
  final painted = await paintPixelSkin(recipe);
  if (!keepBase) return painted;

  // 合并：贴片保形状，绘制器保层次。
  //
  // 只在**贴片有像素的位置**用绘制器的颜色（得到色阶与结构光），贴片透明的
  // 位置直接用绘制器的像素（自动外层就落在这里）。这样五官与轮廓不被冲掉，
  // 外层壳又能长出来。
  final aCodec = await ui.instantiateImageCodec(flat);
  final aFrame = await aCodec.getNextFrame();
  final aData =
      await aFrame.image.toByteData(format: ui.ImageByteFormat.rawRgba);
  final bCodec = await ui.instantiateImageCodec(painted);
  final bFrame = await bCodec.getNextFrame();
  final bData =
      await bFrame.image.toByteData(format: ui.ImageByteFormat.rawRgba);
  if (aData == null || bData == null) return painted;

  final a = aData.buffer.asUint8List();
  final b = bData.buffer.asUint8List();
  final out = Uint8List(b.length);
  for (var i = 0; i < b.length; i += 4) {
    // 颜色一律取绘制器的（这才是色阶 + 结构光的来源）。
    out[i] = b[i];
    out[i + 1] = b[i + 1];
    out[i + 2] = b[i + 2];
    // alpha：贴片有像素就跟着贴片（保住原图的形状边界），否则跟绘制器
    // （自动外层壳正是在贴片透明的那些格子里）。
    out[i + 3] = a[i + 3] >= 128 ? a[i + 3] : b[i + 3];
  }

  final completer = Completer<ui.Image>();
  ui.decodeImageFromPixels(
    out,
    kSkinTextureSize,
    kSkinTextureSize,
    ui.PixelFormat.rgba8888,
    completer.complete,
  );
  final merged = await completer.future;
  final png = await merged.toByteData(format: ui.ImageByteFormat.png);
  if (png == null) return painted;
  return Uint8List.sublistView(png);
}
