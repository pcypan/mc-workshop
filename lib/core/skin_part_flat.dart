/// 逐部件「单色占比」预检：把「整张一片平色」的兜底扩到每个部位。
///
/// 原来的兜底只看整张四视图：`distinct <= 2 || topShare >= 0.97`。它拦得住
/// 「整张灰糊图」，拦不住更常见的一种失败 —— **头画得挺细，躯干从胸口到腰
/// 一整块纯绿**。视觉模型对这种情况经常判通过（它看到头就给了分），于是
/// 回炉不会触发，用户拿到一张「上面像人、下面像塑料模特」的皮肤。
///
/// 这里按 UV 面表逐面统计（只统计不透明像素）：
/// - [SkinPartFlat.distinct] 这一面出现过多少种颜色；
/// - [SkinPartFlat.topShare] 最多的那种占多少。
///
/// 判「平」要同时满足「颜色少」和「一种颜色占绝大多数」：只有 4 种色但按
/// 明暗分成 3 档铺满，是正常画法；只有 1 种色铺满 96%，才是没画。
library;

import 'dart:typed_data';

import 'skin_uv_layout.dart';

/// 一个面（部位 + 朝向）的配色统计。
class SkinPartFlat {
  const SkinPartFlat({
    required this.part,
    required this.face,
    required this.distinct,
    required this.topShare,
    required this.opaque,
  });

  final String part;
  final SkinFace face;

  /// 这一面出现过多少种颜色。
  final int distinct;

  /// 最多的那一种颜色占比（0..1）。
  final double topShare;

  /// 不透明像素数。
  final int opaque;

  /// 是否判「平」。空面（几乎全透明）不算平 —— 那是没穿外层，不是画糊了。
  bool get flat => opaque >= 12 && distinct <= 2 && topShare >= 0.90;

  String get label => '$part.${face.wire}';

  @override
  String toString() => '$label colors=$distinct share='
      '${(topShare * 100).round()}%';
}

/// 判「平」时该看的那些面：正/背是玩家最常看到的，头只看后脑。
///
/// 刻意不查顶面和底面：顶面 8×4 只有 32 格，一顶纯色帽子完全合理；
/// 底面同理（鞋底没人看）。手脚的侧面只有 4 格宽，也容易误判。
const List<(String, SkinFace)> kFlatCheckFaces = [
  ('body', SkinFace.front),
  ('body', SkinFace.back),
  ('rightArm', SkinFace.front),
  ('leftArm', SkinFace.front),
  ('rightLeg', SkinFace.front),
  ('leftLeg', SkinFace.front),
  ('head', SkinFace.back),
];

/// 统计单个面的配色。
SkinPartFlat partFlatStats(
  Uint8List rgba,
  String part,
  SkinFace face, {
  bool outer = false,
}) {
  final r = skinFaceRect(part, face, outer: outer);
  final counts = <int, int>{};
  var opaque = 0;
  for (var y = r.y; y < r.y + r.h; y++) {
    for (var x = r.x; x < r.x + r.w; x++) {
      final o = (y * 64 + x) * 4;
      if (o + 3 >= rgba.length) continue;
      if (rgba[o + 3] < 8) continue;
      opaque++;
      final key = (rgba[o] << 16) | (rgba[o + 1] << 8) | rgba[o + 2];
      counts[key] = (counts[key] ?? 0) + 1;
    }
  }
  if (opaque == 0) {
    return SkinPartFlat(
      part: part,
      face: face,
      distinct: 0,
      topShare: 1,
      opaque: 0,
    );
  }
  var top = 0;
  for (final v in counts.values) {
    if (v > top) top = v;
  }
  return SkinPartFlat(
    part: part,
    face: face,
    distinct: counts.length,
    topShare: top / opaque,
    opaque: opaque,
  );
}

/// 所有「平」得该拦的面，按占比从高到低排。
List<SkinPartFlat> flatSkinParts(Uint8List rgba) {
  final out = <SkinPartFlat>[];
  for (final (part, face) in kFlatCheckFaces) {
    final s = partFlatStats(rgba, part, face);
    if (s.flat) out.add(s);
  }
  out.sort((a, b) => b.topShare.compareTo(a.topShare));
  return out;
}
