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
import 'dart:typed_data';
import 'dart:ui' as ui;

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
