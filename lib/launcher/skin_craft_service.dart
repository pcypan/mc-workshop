/// 图片转皮肤：把任意图片（PNG/JPG/WEBP）转换成 64×64 Minecraft 皮肤贴图。
///
/// 三种处理方式：
/// - stretch：整张图拉伸铺满 64×64，颜色随机分布在身体上，抽象效果。
/// - cover：保持比例居中裁剪成正方形再缩放，最通用。
/// - head：图片只放到头部正面 8×8，其余部位用基础配色，效果最直观。
///
/// 全程在本机完成，不联网。输出标准 64×64 RGBA PNG，可直接进皮肤库。
library;

import 'dart:typed_data';
import 'dart:ui' as ui;

/// 图片转皮肤的处理方式。
enum SkinCraftMode { stretch, cover, head }

extension SkinCraftModeX on SkinCraftMode {
  String get label => switch (this) {
        SkinCraftMode.stretch => '拉伸铺满',
        SkinCraftMode.cover => '裁剪填充',
        SkinCraftMode.head => '只做头像',
      };

  String get description => switch (this) {
        SkinCraftMode.stretch => '整张图铺满皮肤贴图，颜色随机分布在身体上',
        SkinCraftMode.cover => '保持比例居中裁剪，身体各处颜色更均匀',
        SkinCraftMode.head => '图片只出现在头部，身体用默认配色，效果最直观',
      };
}

/// 皮肤贴图边长（Java 版 64×64）。
const int kSkinTextureSize = 64;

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
  }

  final picture = recorder.endRecording();
  final out = await picture.toImage(kSkinTextureSize, kSkinTextureSize);
  final data = await out.toByteData(format: ui.ImageByteFormat.png);
  if (data == null) throw StateError('PNG 编码失败');
  return Uint8List.sublistView(data);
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
