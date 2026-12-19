/// 本地美学分：同一批 3 张里挑一张「最像人画的」排第一个。
///
/// 为什么需要：批量生成永远把第 1 张排在最前，但第 1 张常常是这一批里最平的
/// 那张（模型第一次回答最保守）。用户又只先看第一张，于是「三张都不好看」的
/// 印象就来自一个可以本地纠正的选择问题。
///
/// 这里只算四个**可解释、无模型**的指标，全部在 64×64 的成品贴图上算：
/// - 色相跨度：整张图有多少种色相。单色糊图（整张绿）一眼假；
/// - 明度跨度：最亮到最暗的落差。全平面 = 没有体积；
/// - 边缘密度：相邻像素的差异比例。太低是糊的，太高是噪点；
/// - 左右对称：正脸中轴镜像的一致度。人画的脸基本对称，歪 1–2 格还好看，
///   歪到 4 格就是手抖。
///
/// 刻意不做的事：不调模型（用户对额度敏感）、不判「好不好看」这种主观结论，
/// 只做**同批之间**的相对排序，所以四段都归一化到 0..1 后加权即可。
library;

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/painting.dart' show Color, HSLColor;

/// 四项分量的权重，和为 1。
const double kAestheticHueWeight = 0.30;
const double kAestheticSpanWeight = 0.25;
const double kAestheticEdgeWeight = 0.25;
const double kAestheticSymmetryWeight = 0.20;

/// 一张贴图的美学分与分项，便于在日志 / 测试里读原因。
class SkinAestheticScore {
  const SkinAestheticScore({
    required this.hueSpread,
    required this.lightnessSpan,
    required this.edgeDensity,
    required this.symmetry,
  });

  /// 色相跨度分（0..1，越高色彩越丰富）。
  final double hueSpread;

  /// 明度跨度分（0..1，越高明暗层次越足）。
  final double lightnessSpan;

  /// 边缘密度分（0..1，落在舒适带里最高）。
  final double edgeDensity;

  /// 左右对称分（0..1）。
  final double symmetry;

  double get total => (hueSpread * kAestheticHueWeight +
          lightnessSpan * kAestheticSpanWeight +
          edgeDensity * kAestheticEdgeWeight +
          symmetry * kAestheticSymmetryWeight)
      .clamp(0.0, 1.0);

  @override
  String toString() => 'hue=${hueSpread.toStringAsFixed(2)} '
      'span=${lightnessSpan.toStringAsFixed(2)} '
      'edge=${edgeDensity.toStringAsFixed(2)} '
      'sym=${symmetry.toStringAsFixed(2)} '
      'total=${total.toStringAsFixed(3)}';
}

/// 算一张 64×64 RGBA 贴图的美学分。
///
/// [rgba] 长度必须是 64*64*4；透明像素（alpha = 0）不参与任何统计，否则
/// 64×64 里那大片空白会把每个指标都稀释掉。
SkinAestheticScore scoreSkinAesthetics(Uint8List rgba) {
  const n = 64 * 64;
  if (rgba.length < n * 4) {
    return const SkinAestheticScore(
      hueSpread: 0,
      lightnessSpan: 0,
      edgeDensity: 0,
      symmetry: 0,
    );
  }

  // —— 一次遍历收集色相 / 明度 ——
  final hueSin = <double, double>{};
  var hueWeight = 0.0;
  final lums = <double>[];
  for (var i = 0; i < n; i++) {
    final o = i * 4;
    if (rgba[o + 3] == 0) continue;
    final c = Color.fromARGB(255, rgba[o], rgba[o + 1], rgba[o + 2]);
    final hsl = HSLColor.fromColor(c);
    lums.add(hsl.lightness);
    if (hsl.saturation < 0.15 || hsl.lightness < 0.12 || hsl.lightness > 0.94) {
      continue; // 描边、白、极暗：不配色相统计
    }
    final bucket = (hsl.hue / 15).floor() * 15.0; // 15° 一格
    hueSin[bucket] = (hueSin[bucket] ?? 0) + hsl.saturation;
    hueWeight += hsl.saturation;
  }

  // 色相跨度：分桶的归一化熵，按 6 个有效色相封顶（再多也看不出更花）。
  var hueSpread = 0.0;
  if (hueWeight > 0) {
    var entropy = 0.0;
    for (final w in hueSin.values) {
      final p = w / hueWeight;
      if (p > 0) entropy -= p * _log2(p);
    }
    hueSpread = (entropy / _log2(6)).clamp(0.0, 1.0);
  }

  // 明度跨度：p10–p90 的落差，0.45 以上算满。
  var spanScore = 0.0;
  if (lums.length > 8) {
    lums.sort();
    final lo = lums[(lums.length * 0.10).floor()];
    final hi = lums[((lums.length - 1) * 0.90).floor()];
    spanScore = ((hi - lo) / 0.45).clamp(0.0, 1.0);
  }

  // 边缘密度：相邻像素的明度差超过 0.06 记一条边。
  var edges = 0;
  var pairs = 0;
  for (var y = 0; y < 64; y++) {
    for (var x = 0; x < 64; x++) {
      final i = y * 64 + x;
      if (rgba[i * 4 + 3] == 0) continue;
      for (final (dx, dy) in const [(1, 0), (0, 1)]) {
        final nx = x + dx, ny = y + dy;
        if (nx >= 64 || ny >= 64) continue;
        final j = ny * 64 + nx;
        if (rgba[j * 4 + 3] == 0) continue;
        pairs++;
        final dl = (_lum(rgba, i) - _lum(rgba, j)).abs();
        if (dl > 0.06) edges++;
      }
    }
  }
  final density = pairs == 0 ? 0.0 : edges / pairs;
  final edgeScore = _bandScore(density, lo: 0.10, hi: 0.26, falloff: 0.16);

  // 左右对称：正脸 8×8（UV 8..15）沿中轴镜像比明度 + 色相。
  // 整张纯色时镜像本来就一致，给中位分而不是满分：那不是「画得对称」。
  final hasVariance = lums.length > 8 && (spanScore > 0.05 || hueSpread > 0.05);
  var symSum = 0.0;
  var symN = 0;
  for (var y = 8; y < 16; y++) {
    for (var x = 8; x < 12; x++) {
      final left = y * 64 + x;
      final right = y * 64 + (23 - x); // 8 ↔ 15, 9 ↔ 14, …
      if (rgba[left * 4 + 3] == 0 || rgba[right * 4 + 3] == 0) continue;
      symN++;
      final dl = (_lum(rgba, left) - _lum(rgba, right)).abs();
      symSum += (1 - (dl / 0.20)).clamp(0.0, 1.0);
    }
  }
  final symmetry = symN == 0
      ? 0.5
      : (!hasVariance ? 0.5 : (symSum / symN).clamp(0.0, 1.0));

  return SkinAestheticScore(
    hueSpread: hueSpread,
    lightnessSpan: spanScore,
    edgeDensity: edgeScore,
    symmetry: symmetry,
  );
}

/// 取多张里美学分最高的下标；空列表返回 -1。
int bestAestheticIndex(List<Uint8List> skins) {
  var best = -1;
  var bestScore = -1.0;
  for (var i = 0; i < skins.length; i++) {
    final s = scoreSkinAesthetics(skins[i]).total;
    if (s > bestScore) {
      bestScore = s;
      best = i;
    }
  }
  return best;
}

double _log2(double x) => math.log(x) / math.ln2;

double _lum(Uint8List rgba, int pixel) {
  final o = pixel * 4;
  // 明度用 Rec.601 亮度，够快也够稳：比 HSL 的 L 更接近肉眼对小色块的读法。
  return (0.299 * rgba[o] + 0.587 * rgba[o + 1] + 0.114 * rgba[o + 2]) / 255;
}

/// 落在 [lo, hi] 里给 1；低于 [lo] 从 0 线性升到 1（越平越接近 0），
/// 高于 [hi] 再往下衰减到 0。
double _bandScore(double v,
    {required double lo, required double hi, required double falloff}) {
  if (v >= lo && v <= hi) return 1;
  if (v < lo) return (v / lo).clamp(0.0, 1.0);
  return (1 - (v - hi) / falloff).clamp(0.0, 1.0);
}
