/// 皮肤编辑共享层：图层定义 + 64×64 RGBA 缓冲与 PNG 的互转。
///
/// 为什么披风也用 64×64 缓冲：底层像素算法（`uv_paint_ops.dart`）与两个编辑页的
/// 手势/画布都假定画布边长固定 64。披风真实尺寸是 64×32，这里把它的像素放进
/// 64×64 缓冲的**前 32 行**（后 32 行留透明），导出时只取前 32 行编码成 64×32 PNG。
/// 这样算法层和画布层都不用为披风单独改尺寸判断。
library;

import 'dart:typed_data';
import 'dart:ui' as ui;

/// 正在编辑的图层。
enum SkinEditLayer {
  skin,
  cape;

  String get label => this == SkinEditLayer.skin ? '皮肤' : '披风';

  /// 该图层真实高度（PNG 高度）。皮肤 64，披风 32。
  int get pngHeight => this == SkinEditLayer.skin ? 64 : 32;

  /// 该图层在 64×64 缓冲中占用的行数。
  int get bufferRows => pngHeight;
}

/// 外层（overlay）部位按钮的提示文案。
///
/// 用户常把「画了外层帽子后 3D 头部出现内外两层」误认成镜像重复绘制，
/// 其实这正是 Minecraft 外层壳的正常机制：外层包在内层外、四边各大一圈，
/// 两层同时渲染、透明处透出内层。两个编辑页共用这段说明，口径一致。
const String kOuterLayerHint =
    '外层是包在内层外的第二层壳（帽子 / 外套 / 袖子 / 裤腿），四边比内层大一圈。'
    '3D 预览里内外两层同时显示、看起来像上下两层是正常效果，透明处会露出内层。'
    '想只看内层，可在 3D 预览里关掉「外层」。';

/// 新建一块 64×64×4 的全透明缓冲。
Uint8List newLayerBuffer() => Uint8List(64 * 64 * 4);

/// PNG 字节 → 64×64×4 RGBA 缓冲。
///
/// [layer] 决定纵向映射：皮肤把源图铺满 64 行；披风把源图铺进前 32 行，
/// 后 32 行保持透明。源图尺寸可变（历史皮肤有 64×32 / 64×128），一律最近邻缩放。
Future<Uint8List?> decodeLayerPng(Uint8List png, SkinEditLayer layer) async {
  try {
    final codec = await ui.instantiateImageCodec(png);
    final frame = await codec.getNextFrame();
    final img = frame.image;
    final bd = await img.toByteData(format: ui.ImageByteFormat.rawRgba);
    if (bd == null) return null;
    final src = bd.buffer.asUint8List();
    final out = newLayerBuffer();
    final rows = layer.bufferRows;
    for (var y = 0; y < rows; y++) {
      final sy = (y * img.height ~/ rows).clamp(0, img.height - 1);
      for (var x = 0; x < 64; x++) {
        final sx = (x * img.width ~/ 64).clamp(0, img.width - 1);
        final si = (sy * img.width + sx) * 4;
        final di = (y * 64 + x) * 4;
        out[di] = src[si];
        out[di + 1] = src[si + 1];
        out[di + 2] = src[si + 2];
        out[di + 3] = src[si + 3];
      }
    }
    return out;
  } catch (_) {
    return null;
  }
}

/// 64×64×4 缓冲 → PNG 字节。
///
/// 皮肤编码整块 64×64；披风只取前 32 行（正好是缓冲起始的连续 `64*32*4`
/// 字节），编码成 64×32。编码失败返回 null，调用方按需提示。
Future<Uint8List?> encodeLayerPng(Uint8List buffer, SkinEditLayer layer) async {
  try {
    final height = layer.pngHeight;
    final bytes = Uint8List.sublistView(buffer, 0, 64 * height * 4);
    final imageBuffer = await ui.ImmutableBuffer.fromUint8List(bytes);
    final descriptor = ui.ImageDescriptor.raw(
      imageBuffer,
      width: 64,
      height: height,
      pixelFormat: ui.PixelFormat.rgba8888,
    );
    final codec = await descriptor.instantiateCodec();
    final frame = await codec.getNextFrame();
    final bd = await frame.image.toByteData(format: ui.ImageByteFormat.png);
    frame.image.dispose();
    return bd?.buffer.asUint8List();
  } catch (_) {
    return null;
  }
}
