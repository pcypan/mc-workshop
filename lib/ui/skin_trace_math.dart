/// 参考图描摹层的纯数学：图片怎么落到画布上、从图上取哪些颜色。
///
/// 和画布/图片解码无关，全部是纯函数——这样「贴到哪个矩形」「翻转后对齐不准」
/// 这类最容易出错的算法可以脱离 GUI 单测。
library;

import 'dart:typed_data';
import 'dart:ui' show Color, Offset, Rect, Size;

/// 把参考图铺到 [target] 里的目标矩形。
///
/// 默认「铺满」（cover）：等比缩放到把 [target] 完全盖住，多出来的部分由
/// 调用方按 [target] 裁掉。这一点很关键——如果是「contain」（整张塞进去），
/// 一张竖版立绘贴到 8×8 的脸上只会剩中间一小条，等于什么都没看到。
///
/// [scale] 在 cover 结果上再乘一次（用户微调），[offset] 是平移。
Rect traceDestRect({
  required Rect target,
  required Size image,
  double scale = 1,
  Offset offset = Offset.zero,
  bool cover = true,
}) {
  if (image.width <= 0 || image.height <= 0) return target;
  final sx = target.width / image.width;
  final sy = target.height / image.height;
  final base = cover ? (sx > sy ? sx : sy) : (sx < sy ? sx : sy);
  final k = base * (scale <= 0 ? 1 : scale);
  final w = image.width * k;
  final h = image.height * k;
  final left = target.center.dx - w / 2 + offset.dx;
  final top = target.center.dy - h / 2 + offset.dy;
  return Rect.fromLTWH(left, top, w, h);
}

/// 「对齐到聚焦部位」用的目标矩形：聚焦某个 UV 面时就是那个面，
/// 看全图时就是整块画布。
Rect traceTargetRect({required Rect viewRect, Rect? faceRect}) =>
    faceRect ?? viewRect;

/// 取色用的区域：把图片坐标里「当前盖住 [visible] 的那一块」反算出来。
///
/// 描摹时用户看到的是「参考图的一部分被铺在面里」，取色就该取这一部分，
/// 而不是整张图的平均色——整图平均出来永远是灰的。[dest] 是图铺到的矩形
/// （见 [traceDestRect]），[visible] 是画布/面矩形；不给 [visible] 时视为
/// dest 整块可见，即取整图。
Rect traceSourceRegion({
  required Rect dest,
  required Size image,
  Rect? visible,
}) {
  if (dest.width <= 0 || dest.height <= 0) return Rect.zero;
  if (image.width <= 0 || image.height <= 0) return Rect.zero;
  final k = dest.width / image.width;
  if (k <= 0) return Rect.zero;
  final view = visible ?? dest;
  final overlap = dest.intersect(view);
  if (overlap.width <= 0 || overlap.height <= 0) return Rect.zero;
  final left = (overlap.left - dest.left) / k;
  final top = (overlap.top - dest.top) / k;
  final whole = Rect.fromLTWH(0, 0, image.width, image.height);
  return Rect.fromLTWH(left, top, overlap.width / k, overlap.height / k)
      .intersect(whole);
}

/// 从 RGBA 字节里按区域抽主色。
///
/// 为什么量化而不是直接取像素：一张真人照片直接取色会得到成百上千种杂色，
/// 画进 64×64 只会脏。这里按 [bucket] 分桶后按面积排序，只给用户几个
/// 可选的「色卡」，点一下才落到前景色。
List<Color> dominantColorsFromRgba({
  required Uint8List rgba,
  required int width,
  required int height,
  Rect? region,
  int count = 8,
  int bucket = 24,
  int alphaMin = 16,
}) {
  if (width <= 0 || height <= 0) return const [];
  final r = _clampRegion(region ?? Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
      width, height);
  final x0 = r.left.floor().clamp(0, width - 1);
  final y0 = r.top.floor().clamp(0, height - 1);
  final x1 = r.right.ceil().clamp(1, width);
  final y1 = r.bottom.ceil().clamp(1, height);
  if (x1 <= x0 || y1 <= y0) return const [];

  // 抽样步长：大图不必逐像素，但保证至少看几百个点。
  final step = (((x1 - x0) * (y1 - y0)) / 20000).ceil().clamp(1, 64);

  final sums = <int, List<int>>{};
  for (var y = y0; y < y1; y += step) {
    for (var x = x0; x < x1; x += step) {
      final i = (y * width + x) * 4;
      if (i + 3 >= rgba.length) continue;
      final a = rgba[i + 3];
      if (a < alphaMin) continue;
      final rr = rgba[i], gg = rgba[i + 1], bb = rgba[i + 2];
      final key = (rr ~/ bucket) << 16 | (gg ~/ bucket) << 8 | (bb ~/ bucket);
      final acc = sums.putIfAbsent(key, () => [0, 0, 0, 0]);
      acc[0] += rr;
      acc[1] += gg;
      acc[2] += bb;
      acc[3] += 1;
    }
  }
  if (sums.isEmpty) return const [];
  final entries = sums.values.toList()
    ..sort((a, b) => b[3].compareTo(a[3]));
  return [
    for (final e in entries.take(count))
      Color.fromARGB(
        255,
        (e[0] / e[3]).round(),
        (e[1] / e[3]).round(),
        (e[2] / e[3]).round(),
      ),
  ];
}

Rect _clampRegion(Rect r, int width, int height) {
  final left = r.left.clamp(0.0, width.toDouble());
  final top = r.top.clamp(0.0, height.toDouble());
  final right = r.right.clamp(0.0, width.toDouble());
  final bottom = r.bottom.clamp(0.0, height.toDouble());
  return Rect.fromLTRB(left, top, right, bottom);
}