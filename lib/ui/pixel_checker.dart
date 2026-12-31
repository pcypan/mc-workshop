/// 透明底棋盘格绘制：把 64×64 的棋盘预渲染成一张小图，之后每帧只需
/// drawImageRect 一次，避免缩放/悬停时重复画上千个小矩形。
library;

import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';

ui.Image? _checker;

ui.Image _checkerImage() {
  final cached = _checker;
  if (cached != null) return cached;
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder);
  canvas.drawRect(
    const Rect.fromLTWH(0, 0, 64, 64),
    Paint()..color = const Color(0xFF1E1E22),
  );
  final light = Paint()..color = const Color(0xFF2A2A2E);
  for (var by = 0; by < 32; by++) {
    for (var bx = 0; bx < 32; bx++) {
      if ((bx + by).isOdd) continue;
      canvas.drawRect(
        Rect.fromLTWH(bx * 2.0, by * 2.0, 2, 2),
        light,
      );
    }
  }
  final img = recorder.endRecording().toImageSync(64, 64);
  _checker = img;
  return img;
}

/// 在 [dst] 内铺满棋盘格（每个格子 2×2 源像素，最近邻采样保持锐利）。
void paintTransparentChecker(Canvas canvas, Rect dst) {
  final paint = Paint()
    ..filterQuality = FilterQuality.none
    ..isAntiAlias = false;
  canvas.drawImageRect(
    _checkerImage(),
    const Rect.fromLTWH(0, 0, 64, 64),
    dst,
    paint,
  );
}
