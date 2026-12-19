/// 把 64×64 皮肤贴图渲染成「正 / 背 / 右 / 左」四视图，供视觉审查使用。
///
/// ## 为什么自己写一个正交渲染器
///
/// 皮肤预览用的是 skinview3d（WebView），那是 UI 组件：要 Flutter 引擎、
/// 要等首帧、还要截屏，既不能进单测，也没法在生成的间隙同步拿到一张图。
/// 而审查只需要「看得清剪影和分区」——正交投影就够，不需要透视、光照、动画。
///
/// 与 `skinpy-extended` 的思路一致：把每个盒子的六个面按 UV 摆回正确位置，
/// 左右肢体按镜像几何翻转。区别是这里只渲染四个正交视图，不做等轴测。
///
/// 输出用于给视觉模型看，所以刻意加了浅灰底、面板之间留缝——纯透明底在
/// 白底聊天窗口里会糊成一片，模型分不清哪块是衣服哪块是空白。
library;

import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

import '../core/skin_uv_layout.dart';
import 'pixel_skin_painter.dart' show encodeRgbaToPng;

// 面 → 矩形的推导与块表都在 core/skin_uv_layout.dart；这里 re-export，
// 让审查模块（skin_review.dart）与测试继续从 turnaround 取同一套符号。
export '../core/skin_uv_layout.dart'
    show SkinFace, kBaseBlocks, kOuterBlocks, kSkinParts, skinFaceRect, skinFaceRectOf;

/// 一个部位在某个视图里的落位。
class _Placement {
  const _Placement(this.part, this.dx, this.dy, this.face, this.flip);

  final String part;
  final int dx, dy;
  final SkinFace face;

  /// 左肢体在游戏里是镜像几何，贴图要水平翻转才是玩家看到的样子。
  final bool flip;
}

/// 四视图的排版（逻辑像素）：正 16 宽、背 16 宽、右 8 宽、左 8 宽，缝 2。
const int _kPanelGap = 2;
const int _kMargin = 1;
const List<int> _kPanelWidths = [16, 16, 8, 8];
const int _kBodyHeight = 32;
const int _kLogicalWidth =
    _kMargin * 2 + 16 + 16 + 8 + 8 + _kPanelGap * 3;
const int _kLogicalHeight = _kBodyHeight + _kMargin * 2;

/// 正面视图：玩家正对镜头，玩家的右手在画面左侧。
List<_Placement> _frontPlacements() => const [
      // 先腿、再身、再臂、最后头：后画的盖住先画的。
      _Placement('rightLeg', 4, 20, SkinFace.front, false),
      _Placement('leftLeg', 8, 20, SkinFace.front, true),
      _Placement('body', 4, 8, SkinFace.front, false),
      _Placement('rightArm', 0, 8, SkinFace.front, false),
      _Placement('leftArm', 12, 8, SkinFace.front, true),
      _Placement('head', 4, 0, SkinFace.front, false),
    ];

/// 背面视图：镜像落位（玩家的右手在画面右侧），用 back 面。
List<_Placement> _backPlacements() => const [
      _Placement('rightLeg', 8, 20, SkinFace.back, false),
      _Placement('leftLeg', 4, 20, SkinFace.back, true),
      _Placement('body', 4, 8, SkinFace.back, false),
      _Placement('rightArm', 12, 8, SkinFace.back, false),
      _Placement('leftArm', 0, 8, SkinFace.back, true),
      _Placement('head', 4, 0, SkinFace.back, false),
    ];

/// 右侧剖：只看近侧（右手臂 / 右腿），深度方向摆到中间。
List<_Placement> _rightProfilePlacements() => const [
      _Placement('rightLeg', 2, 20, SkinFace.right, false),
      _Placement('body', 2, 8, SkinFace.right, false),
      _Placement('rightArm', 2, 8, SkinFace.right, false),
      _Placement('head', 0, 0, SkinFace.right, false),
    ];

/// 左侧剖：镜像的一套，用 left 面。
List<_Placement> _leftProfilePlacements() => const [
      _Placement('leftLeg', 2, 20, SkinFace.left, true),
      _Placement('body', 2, 8, SkinFace.left, false),
      _Placement('leftArm', 2, 8, SkinFace.left, true),
      _Placement('head', 0, 0, SkinFace.left, false),
    ];

/// 渲染结果：原始 RGBA 与尺寸（测试直接读像素，不必解码 PNG）。
class SkinTurnaround {
  const SkinTurnaround(this.rgba, this.width, this.height);

  final Uint8List rgba;
  final int width;
  final int height;

  Future<Uint8List> toPng() => encodeRgbaToPng(rgba, width, height);
}

/// 把 64×64 RGBA 皮肤贴图渲染成四视图。
///
/// [scale] 是每个皮肤像素放大成多少屏幕像素；12 时输出 672×408，
/// 足够视觉模型看清面部与接缝，又不至于大得浪费 token。
SkinTurnaround renderTurnaroundRgba(
  Uint8List skin, {
  int scale = 12,
}) {
  if (skin.length < 64 * 64 * 4) {
    throw ArgumentError.value(
        skin.length, 'skin', '皮肤贴图必须是 64×64 RGBA（至少 16384 字节）');
  }
  final width = _kLogicalWidth * scale;
  final height = _kLogicalHeight * scale;
  final out = Uint8List(width * height * 4);
  // 浅灰底：透明底在白底聊天窗里分不清「空白」和「白色衣服」。
  for (var i = 0; i < out.length; i += 4) {
    out[i] = 0xF2;
    out[i + 1] = 0xF2;
    out[i + 2] = 0xF4;
    out[i + 3] = 0xFF;
  }

  final panels = <List<_Placement>>[
    _frontPlacements(),
    _backPlacements(),
    _rightProfilePlacements(),
    _leftProfilePlacements(),
  ];
  var panelX = _kMargin;
  for (var p = 0; p < panels.length; p++) {
    for (final pl in panels[p]) {
      // 内层打底、外层叠上去。我们自己的 painter 会先把外层烘进内层，
      // 但社区皮肤 / 以后逆向导入的旧皮肤常有「只存在外层」的头发、外套、
      // 袖套，只画内层会让视觉模型误判成「背面没设计」。
      for (final outer in const [false, true]) {
        if (!(outer ? kOuterBlocks : kBaseBlocks).containsKey(pl.part)) {
          continue;
        }
        _blit(
          skin: skin,
          rect: skinFaceRect(pl.part, pl.face, outer: outer),
          out: out,
          outWidth: width,
          outHeight: height,
          destX: panelX + pl.dx,
          destY: _kMargin + pl.dy,
          scale: scale,
          flip: pl.flip,
        );
      }
    }
    panelX += _kPanelWidths[p] + _kPanelGap;
  }
  return SkinTurnaround(out, width, height);
}

/// 四视图 PNG（给视觉模型 / 日志用）。
Future<Uint8List> renderTurnaroundPng(Uint8List skin, {int scale = 12}) =>
    renderTurnaroundRgba(skin, scale: scale).toPng();

/// 把一个 UV 面按 [scale] 放大贴到画布上；alpha=0 的像素保留底色。
void _blit({
  required Uint8List skin,
  required ({int x, int y, int w, int h}) rect,
  required Uint8List out,
  required int outWidth,
  required int outHeight,
  required int destX,
  required int destY,
  required int scale,
  required bool flip,
}) {
  for (var row = 0; row < rect.h; row++) {
    for (var col = 0; col < rect.w; col++) {
      final sx = rect.x + (flip ? rect.w - 1 - col : col);
      final sy = rect.y + row;
      if (sx < 0 || sy < 0 || sx >= 64 || sy >= 64) continue;
      final si = (sy * 64 + sx) * 4;
      final a = skin[si + 3];
      if (a == 0) continue;
      final px0 = (destX + col) * scale;
      final py0 = (destY + row) * scale;
      for (var dy = 0; dy < scale; dy++) {
        final py = py0 + dy;
        if (py < 0 || py >= outHeight) continue;
        for (var dx = 0; dx < scale; dx++) {
          final px = px0 + dx;
          if (px < 0 || px >= outWidth) continue;
          final di = (py * outWidth + px) * 4;
          // 源像素带 alpha（外层半透明），按 alpha 与底色混合后再写。
          final t = a / 255.0;
          out[di] = (skin[si] * t + out[di] * (1 - t)).round();
          out[di + 1] = (skin[si + 1] * t + out[di + 1] * (1 - t)).round();
          out[di + 2] = (skin[si + 2] * t + out[di + 2] * (1 - t)).round();
          out[di + 3] = 0xFF;
        }
      }
    }
  }
}

/// 把已编码的 PNG 解回 RGBA，交给审查用。
///
/// 用 dart:ui 解码而不是引第三方 image 包：编码已经有 `encodeRgbaToPng`，
/// 解码走同一套引擎，字节序（rgba8888 / bgra8888）只需要在一处处理。
Future<({Uint8List rgba, int width, int height})> decodePngToRgba(
    Uint8List png) async {
  final completer = Completer<ui.Image>();
  ui.decodeImageFromList(png, completer.complete);
  final image = await completer.future;
  final bytes = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
  if (bytes == null) throw StateError('PNG 解码失败');
  final rgba = Uint8List.sublistView(bytes);
  final result = (rgba: rgba, width: image.width, height: image.height);
  image.dispose();
  return result;
}
