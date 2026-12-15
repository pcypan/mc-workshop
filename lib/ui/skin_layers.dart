/// 五期：皮肤绘制图层 —— 数据模型与合成纯函数。
///
/// 约束（对齐技术方案 §五（一））：
///   - 固定上限 [kMaxSkinLayers] 层；默认只有 1 层，老流程无感；
///   - 每层 64×64 RGBA，附带 名称 / 可见 / 锁定 / 不透明度；
///   - 合成：自下而上 source-over（层序 0 在最底、末尾在最上）；
///   - 任何时刻只有活动层接收编辑（由手绘页 `_pixels` 指向活动层缓冲保证）；
///   - 导出：内层（角色本体 UV 面）必须不透明，透明/半透明像素用兜底不透明色补平；
///     外层（帽子 / 外套叠加面）保留透明与半透明。
///
/// 本文件只放纯函数与模型，不依赖 Flutter，方便单测。
library;

import 'dart:typed_data';

import 'skin_uv_faces.dart' show kAllSkinFaces;

/// 绘制图层上限（含底层）。
const int kMaxSkinLayers = 8;

/// 单层像素字节数：64×64×RGBA。
const int kSkinLayerPixels = 64 * 64 * 4;

/// 内层格掩码：1 = 该格属于角色本体（非帽子/外套叠加面）。
final Uint8List kInnerSkinMask = _buildInnerMask();

Uint8List _buildInnerMask() {
  final m = Uint8List(64 * 64);
  for (final f in kAllSkinFaces) {
    if (f.outer) continue;
    for (var y = f.y; y < f.y + f.h; y++) {
      for (var x = f.x; x < f.x + f.w; x++) {
        if (x >= 0 && y >= 0 && x < 64 && y < 64) m[y * 64 + x] = 1;
      }
    }
  }
  return m;
}

/// 某一格是否属于内层（角色本体）。
bool isInnerSkinCell(int x, int y) =>
    x >= 0 && y >= 0 && x < 64 && y < 64 && kInnerSkinMask[y * 64 + x] != 0;

/// 一个绘制图层。像素缓冲可原地修改（画笔 / 部件 / 换色都直接改活动层缓冲）。
class SkinLayer {
  SkinLayer({
    required this.id,
    required this.name,
    required this.pixels,
    this.visible = true,
    this.locked = false,
    double opacity = 1.0,
  }) : opacity = opacity.clamp(0.0, 1.0);

  final String id;
  String name;
  final Uint8List pixels;
  bool visible;
  bool locked;
  double opacity;

  /// 深拷贝：撤销快照与草稿都要和当前缓冲解耦。
  SkinLayer copy() => SkinLayer(
        id: id,
        name: name,
        pixels: Uint8List.fromList(pixels),
        visible: visible,
        locked: locked,
        opacity: opacity,
      );

  @override
  String toString() =>
      'SkinLayer($id, $name, visible:$visible, locked:$locked, opacity:$opacity)';
}

/// 把 [src] 按 source-over 叠到 [dst] 上（直通 alpha，原地修改 [dst]）。
void blendLayerInto(Uint8List dst, Uint8List src, double opacity) {
  final op = opacity.clamp(0.0, 1.0);
  if (op <= 0) return;
  final full = op >= 0.999;
  for (var i = 0; i < kSkinLayerPixels; i += 4) {
    final sa8 = src[i + 3];
    if (sa8 == 0) continue;
    if (full) {
      if (sa8 == 255) {
        dst[i] = src[i];
        dst[i + 1] = src[i + 1];
        dst[i + 2] = src[i + 2];
        dst[i + 3] = 255;
        continue;
      }
      final sa = sa8 / 255.0;
      final da = dst[i + 3] / 255.0;
      final oa = sa + da * (1 - sa);
      if (oa <= 0) continue;
      final w = da * (1 - sa);
      dst[i] = ((src[i] * sa + dst[i] * w) / oa).round().clamp(0, 255);
      dst[i + 1] = ((src[i + 1] * sa + dst[i + 1] * w) / oa).round().clamp(0, 255);
      dst[i + 2] = ((src[i + 2] * sa + dst[i + 2] * w) / oa).round().clamp(0, 255);
      dst[i + 3] = (oa * 255).round().clamp(0, 255);
      continue;
    }
    final sa = sa8 / 255.0 * op;
    final da = dst[i + 3] / 255.0;
    final oa = sa + da * (1 - sa);
    if (oa <= 0) continue;
    final w = da * (1 - sa);
    dst[i] = ((src[i] * sa + dst[i] * w) / oa).round().clamp(0, 255);
    dst[i + 1] = ((src[i + 1] * sa + dst[i + 1] * w) / oa).round().clamp(0, 255);
    dst[i + 2] = ((src[i + 2] * sa + dst[i + 2] * w) / oa).round().clamp(0, 255);
    dst[i + 3] = (oa * 255).round().clamp(0, 255);
  }
}

/// 自下而上 source-over 合成所有可见层，得到预览 / 导出用的 64×64。
///
/// 只有一个可见层且不透明度满时直接返回它的拷贝（逐字节一致，零舍入误差）。
Uint8List compositeSkinLayers(List<SkinLayer> layers) {
  final visible = [
    for (final l in layers)
      if (l.visible && l.opacity > 0) l
  ];
  if (visible.isEmpty) return Uint8List(kSkinLayerPixels);
  if (visible.length == 1 && visible.first.opacity >= 0.999) {
    return Uint8List.fromList(visible.first.pixels);
  }
  final out = Uint8List(kSkinLayerPixels);
  for (final l in visible) {
    blendLayerInto(out, l.pixels, l.opacity);
  }
  return out;
}

/// 把上层 [top] 合入下层 [below]，返回合并后的新缓冲（两端原缓冲都不改）。
/// 上层隐藏或全透明时等同下层拷贝。
Uint8List mergeLayerPixels(SkinLayer below, SkinLayer top) {
  final out = Uint8List.fromList(below.pixels);
  if (top.visible && top.opacity > 0) {
    blendLayerInto(out, top.pixels, top.opacity);
  }
  return out;
}

/// 取图里出现次数最多的不透明颜色（0xRRGGBB）；一个不透明像素都没有时返回 [fallback]。
int dominantOpaqueRgb(Uint8List buf, {int fallback = 0x3A6EA5}) {
  final counts = <int, int>{};
  for (var i = 0; i < kSkinLayerPixels; i += 4) {
    if (buf[i + 3] != 255) continue;
    final rgb = (buf[i] << 16) | (buf[i + 1] << 8) | buf[i + 2];
    counts[rgb] = (counts[rgb] ?? 0) + 1;
  }
  var best = -1;
  var bestN = 0;
  counts.forEach((rgb, n) {
    if (n > bestN) {
      bestN = n;
      best = rgb;
    }
  });
  return best < 0 ? (fallback & 0xFFFFFF) : best;
}

/// 内层不透明归一：内层区域里 alpha < 255 的像素补齐为不透明。
///
///   - alpha == 0：直接填兜底色；
///   - 0 < alpha < 255：按 alpha 叠到兜底色上再置 alpha=255（半透明内层在 Java 版
///     同样会被判成非法贴图，一并压平）；
///   - 外层区域原样保留（允许透明 / 半透明）；
///   - [fallbackRgb] 不给时取合成图里最常见的不透明色（全透明图退回默认色）。
///
/// 返回新缓冲，不修改入参。
Uint8List normalizeInnerOpaque(Uint8List buf, {int? fallbackRgb}) {
  final out = Uint8List.fromList(buf);
  final fb = (fallbackRgb ?? dominantOpaqueRgb(buf)) & 0xFFFFFF;
  final fr = (fb >> 16) & 0xFF;
  final fg = (fb >> 8) & 0xFF;
  final fbl = fb & 0xFF;
  for (var idx = 0; idx < 64 * 64; idx++) {
    if (kInnerSkinMask[idx] == 0) continue;
    final i = idx * 4;
    final a = out[i + 3];
    if (a == 255) continue;
    if (a == 0) {
      out[i] = fr;
      out[i + 1] = fg;
      out[i + 2] = fbl;
      out[i + 3] = 255;
    } else {
      final af = a / 255.0;
      out[i] = (out[i] * af + fr * (1 - af)).round().clamp(0, 255);
      out[i + 1] = (out[i + 1] * af + fg * (1 - af)).round().clamp(0, 255);
      out[i + 2] = (out[i + 2] * af + fbl * (1 - af)).round().clamp(0, 255);
      out[i + 3] = 255;
    }
  }
  return out;
}

/// 内层是否全部不透明（导出校验用）。
bool innerAllOpaque(Uint8List buf) {
  for (var idx = 0; idx < 64 * 64; idx++) {
    if (kInnerSkinMask[idx] == 0) continue;
    if (buf[idx * 4 + 3] != 255) return false;
  }
  return true;
}