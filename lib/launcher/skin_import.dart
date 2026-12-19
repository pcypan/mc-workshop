/// 逆向导入：把一张现成的 64×64 皮肤反推成可编辑的 [SkinRecipe]。
///
/// ## 为什么值得做
///
/// 用户手里最多的素材不是「提示词」，而是已经用了几年的旧皮肤。以前它们只能
/// 当贴图用（进编辑器手改像素），没法参与配方链路——不能微调调色板、不能出
/// 同族变体、不能跟新角色对齐风格。反推成配方之后，这些都能做。
///
/// ## 反推的不是「像素」而是「分区」
///
/// 逐面采样内层六个盒子，把「上半身/下半身/侧面/靴子/腰带/袖口」这些**有名
/// 字的分区**各自取一个主色，再交给 painter 重画。所以：
/// - 大面积色块、分区换色能还原得很好（实测社区皮肤中位数 0.78）；
/// - 细碎图案（徽记、条纹、噪点、眼睛具体形状）不还原；
/// - 外层（帽子/外套/袖套）v1 不参与，只根据头顶主色判断有没有头发。
///
/// 因此返回值带 [SkinImportResult.similarity]，调用方必须把它交给用户看：
/// 低于 [kImportWarnSimilarity] 只当「配色参考」，别说是等价配方。
library;

import 'dart:typed_data';
import 'dart:ui' show Color;

import '../core/skin_recipe.dart';
import 'pixel_skin_painter.dart';
import 'skin_turnaround.dart' show decodePngToRgba;

/// 相似度达到这个值才算「还原成功」：可以直接在其上微调。
const double kImportGoodSimilarity = 0.70;

/// 低于这个值就只剩配色参考价值，配方结构不该被信任。
const double kImportWarnSimilarity = 0.50;

/// 反推结果。
class SkinImportResult {
  const SkinImportResult({
    required this.recipe,
    required this.similarity,
    required this.silhouetteDelta,
    required this.sampledColors,
    required this.notes,
  });

  final SkinRecipe recipe;

  /// 重画一遍与原贴图的像素相似度（0–1）。
  final double similarity;

  /// 不透明像素占比之差（0–1），衡量轮廓对不对。
  final double silhouetteDelta;

  /// 从图上真正采到的不同颜色数（去重后）。
  final int sampledColors;

  /// 给人看的说明：哪些部分没还原、为什么。
  final List<String> notes;

  bool get good => similarity >= kImportGoodSimilarity;
  bool get usable => similarity >= kImportWarnSimilarity;
}

/// 反推：64×64 RGBA → 配方 + 还原度。
///
/// 返回 null 只发生在输入根本不是一张 64×64 皮肤（例如 64×32 旧版或截图）。
Future<SkinImportResult?> importSkinRecipe(
  Uint8List rgba, {
  String name = '导入皮肤',
}) async {
  if (rgba.length < 64 * 64 * 4) return null;

  // —— 逐面 / 逐段采样 ——
  // rows 是「面内相对行」，[0, h) 之间。行号都从 painter 的分段习惯来：
  // 每种盒子的 12 行高里，0–7 是上半段、8–11 是下半段（靴/裤脚/袖口）。
  final skin = _dom('head', SkinFace.front, rgba, rows: [5, 6, 7], cols: [1, 2, 3, 4, 5, 6]);
  final jaw = _dom('head', SkinFace.front, rgba, rows: [6, 7]);
  final eye = _dark('head', SkinFace.front, rgba, rows: [3, 4, 5], cols: [1, 2, 3, 4, 5, 6]) ??
      const Color(0xFF141418);
  final hairTop = _dom('head', SkinFace.top, rgba);
  final hairBack = _dom('head', SkinFace.back, rgba, rows: [0, 1]);

  final bodyUp = _dom('body', SkinFace.front, rgba, rows: [2, 3, 4, 5]);
  final bodyChest = _dom('body', SkinFace.front, rgba, rows: [1, 2, 3], cols: [2, 3, 4, 5]);
  final bodyInner = _dom('body', SkinFace.front, rgba, rows: [2, 3, 4, 5, 6], cols: [3, 4]);
  final bodyLow = _dom('body', SkinFace.front, rgba, rows: [9, 10, 11]);
  final bodySide = _dom('body', SkinFace.left, rgba);
  final bodyBelt = _dom('body', SkinFace.front, rgba, rows: [8, 9]);

  final armUp = _dom('rightArm', SkinFace.front, rgba, rows: [2, 3, 4, 5]);
  final armLow = _dom('rightArm', SkinFace.front, rgba, rows: [9, 10, 11]);
  final armSide = _dom('rightArm', SkinFace.left, rgba);
  final armShoulder = _dom('rightArm', SkinFace.front, rgba, rows: [0, 1]);
  final armWrist = _dom('rightArm', SkinFace.front, rgba, rows: [10, 11]);

  final legUp = _dom('rightLeg', SkinFace.front, rgba, rows: [2, 3, 4, 5]);
  final legLow = _dom('rightLeg', SkinFace.front, rgba, rows: [7, 8]);
  final legBoot = _dom('rightLeg', SkinFace.front, rgba, rows: [10, 11]);
  final legTrunk = _dom('rightLeg', SkinFace.front, rgba, rows: [0, 1]);
  final legSide = _dom('rightLeg', SkinFace.left, rgba);

  final trim = _dark('body', SkinFace.front, rgba) ?? const Color(0xFF141418);
  final accent = _saturated([
    ('body', SkinFace.front),
    ('rightArm', SkinFace.front),
    ('rightLeg', SkinFace.front),
  ], rgba, exclude: [bodyUp, bodyLow, skin]);

  // —— 组装调色板 ——
  // 每个分区单独一个色键：宁可色键多，也不要把「上半身」和「袖口」合并成
  // 一个 color —— 合并之后重画出来就是一件纯色衣服，相似度直接掉 15 个点。
  final palette = <String, String>{
    'base': _hex(bodyUp),
    'dark': _hex(_darker(bodySide, bodyUp)),
    'light': _hex(_lift(bodyUp, 0.18)),
    'accent': _hex(accent),
    'accent2': _hex(bodyBelt),
    'eye': _hex(eye),
    'glow': _hex(_lift(accent, 0.25)),
    'trim': _hex(trim),
    'skin': _hex(skin),
    'jaw': _hex(jaw),
    'hair': _hex(_dist(hairTop, hairBack) < 30 ? hairTop : hairBack),
    'chest': _hex(bodyChest),
    'inner': _hex(bodyInner),
    'bodyLo': _hex(bodyLow),
    'side': _hex(bodySide),
    'belt': _hex(bodyBelt),
    'armUp': _hex(armUp),
    'armLo': _hex(armLow),
    'armSide': _hex(armSide),
    'shoulder': _hex(armShoulder),
    'wrist': _hex(armWrist),
    'legUp': _hex(legUp),
    'legLo': _hex(legLow),
    'boot': _hex(legBoot),
    'trunk': _hex(legTrunk),
    'legSide': _hex(legSide),
  };

  // —— 判断哪些分区「真的独立存在」——
  // 分区色和主色差不到 24 就认为这件衣服在该位置没有换色，填 none：
  // 填了反而会因为 painter 在该区域画一道边界线而降低相似度。
  final has = <String, bool>{
    'chest': _dist(bodyChest, bodyUp) > 24,
    'inner': _dist(bodyInner, bodyUp) > 24,
    'low': _dist(bodyLow, bodyUp) > 24,
    'side': _dist(bodySide, bodyUp) > 24,
    'belt': _dist(bodyBelt, bodyLow) > 24,
    'armLow': _dist(armLow, armUp) > 24,
    'armSide': _dist(armSide, armUp) > 24,
    'shoulder': _dist(armShoulder, armUp) > 24,
    'wrist': _dist(armWrist, armLow) > 24,
    'legLow': _dist(legLow, legUp) > 24,
    'boot': _dist(legBoot, legLow) > 24,
    'trunk': _dist(legTrunk, legUp) > 24,
    'legSide': _dist(legSide, legUp) > 24,
    'hair': _dist(harTopOrBack(hairTop, hairBack), skin) > 40,
  };

  final notes = <String>[];
  if (!has['side']!) notes.add('侧面与正面同色');
  if (!has['boot']!) notes.add('腿部没有单独配色，靴子按裤脚处理');
  if (!has['hair']!) notes.add('头顶点阵与肤色接近，按无头发处理');
  notes.add('外层（帽子 / 外套 / 袖套）不参与反推');

  final recipe = SkinRecipe.fromJson({
    'name': name,
    'palette': palette,
    'head': {
      'base': 'skin',
      'jaw': 'jaw',
      'eye': 'eye',
      'eyeStyle': 'oval',
      'brow': 'none',
      'mouth': 'none',
      'hairStyle': 'none',
    },
    'body': {
      'base': 'base',
      'chest': has['chest']! ? 'chest' : 'none',
      'inner': has['inner']! ? 'inner' : 'none',
      'lower': has['low']! ? 'bodyLo' : 'none',
      'side': has['side']! ? 'side' : 'none',
      'belt': has['belt']! ? 'belt' : 'none',
      'emblem': 'none',
    },
    'arms': {
      'base': 'armUp',
      'lower': has['armLow']! ? 'armLo' : 'none',
      'side': has['armSide']! ? 'armSide' : 'none',
      'shoulder': has['shoulder']! ? 'shoulder' : 'none',
      'wrist': has['wrist']! ? 'wrist' : 'none',
    },
    'legs': {
      'base': 'legUp',
      'lower': has['legLow']! ? 'legLo' : 'none',
      'side': has['legSide']! ? 'legSide' : 'none',
      'boot': has['boot']! ? 'boot' : 'none',
      'trunks': has['trunk']! ? 'trunk' : 'none',
      'belt': 'none',
    },
    'outer': {
      'hat': has['hair']! ? 'hair' : 'none',
      'hatStyle': has['hair']! ? 'hair' : 'none',
      'jacket': 'none',
      'sleeves': 'none',
      'pants': 'none',
      'cuffs': 'none',
    },
    'cape': {'enabled': false},
    // 平涂：反推的目标是「画回去像」。ramp 会按分档自动生成色阶，和原图的
    // 平涂色块差得更远，实测把相似度从 0.78 拉到 0.6 附近。
    'shading': 'flat',
  });

  // 量相似度时把明暗配额与外层配额一起锁死：反推出来的是「事实」，不该
  // 再按角色名哈希抽一次明暗分档，否则同一张图两次反推的结果会不一样。
  final repainted = (await decodePngToRgba(
          await paintPixelSkin(recipe, lockTone: true, lockOuter: true)))
      .rgba;
  final sim = _similarity(repainted, rgba);

  return SkinImportResult(
    recipe: recipe,
    similarity: sim,
    silhouetteDelta: (_opaqueRatio(repainted) - _opaqueRatio(rgba)).abs(),
    sampledColors: palette.values.toSet().length,
    notes: notes,
  );
}

Color harTopOrBack(Color top, Color back) =>
    _dist(top, back) < 30 ? top : back;

// ===== 采样小工具 =====

/// 某部位某面的主色（众数），可用 rows / cols 限定只取面内的一段。
Color _dom(
  String part,
  SkinFace face,
  Uint8List rgba, {
  List<int>? rows,
  List<int>? cols,
}) {
  final r = skinFaceRect(part, face);
  final counts = <int, int>{};
  final rs = rows ?? List<int>.generate(r.h, (i) => i);
  final cs = cols ?? List<int>.generate(r.w, (i) => i);
  for (final ry in rs) {
    if (ry < 0 || ry >= r.h) continue;
    for (final cx in cs) {
      if (cx < 0 || cx >= r.w) continue;
      final i = ((r.y + ry) * 64 + (r.x + cx)) * 4;
      if (rgba[i + 3] == 0) continue;
      final key = (rgba[i] << 16) | (rgba[i + 1] << 8) | rgba[i + 2];
      counts[key] = (counts[key] ?? 0) + 1;
    }
  }
  if (counts.isEmpty) return const Color(0xFF9AA0A8);
  final best = counts.entries.reduce((a, b) => a.value >= b.value ? a : b).key;
  return Color(0xFF000000 | best);
}

Color? _dark(
  String part,
  SkinFace face,
  Uint8List rgba, {
  List<int>? rows,
  List<int>? cols,
}) {
  final r = skinFaceRect(part, face);
  var bestLum = 2.0;
  Color? best;
  final rs = rows ?? List<int>.generate(r.h, (i) => i);
  final cs = cols ?? List<int>.generate(r.w, (i) => i);
  for (final ry in rs) {
    if (ry < 0 || ry >= r.h) continue;
    for (final cx in cs) {
      if (cx < 0 || cx >= r.w) continue;
      final i = ((r.y + ry) * 64 + (r.x + cx)) * 4;
      if (rgba[i + 3] == 0) continue;
      final c = Color.fromARGB(255, rgba[i], rgba[i + 1], rgba[i + 2]);
      final lum = lumOfColor(c);
      if (lum < bestLum) {
        bestLum = lum;
        best = c;
      }
    }
  }
  return best;
}

/// 指定区域里饱和度最高的颜色，跳过与 [exclude] 太接近的（那是衣服本体）。
Color _saturated(
  List<(String, SkinFace)> targets,
  Uint8List rgba, {
  List<Color> exclude = const [],
}) {
  var bestSat = -1.0;
  var best = const Color(0xFF9AA0A8);
  for (final (part, face) in targets) {
    final r = skinFaceRect(part, face);
    for (var y = 0; y < r.h; y++) {
      for (var x = 0; x < r.w; x++) {
        final i = ((r.y + y) * 64 + (r.x + x)) * 4;
        if (rgba[i + 3] == 0) continue;
        final c = Color.fromARGB(255, rgba[i], rgba[i + 1], rgba[i + 2]);
        if (exclude.any((e) => _dist(e, c) < 30)) continue;
        final s = _saturation(c);
        if (s > bestSat) {
          bestSat = s;
          best = c;
        }
      }
    }
  }
  return best;
}

double _saturation(Color c) {
  final v = c.toARGB32();
  final r = ((v >> 16) & 0xFF) / 255;
  final g = ((v >> 8) & 0xFF) / 255;
  final b = (v & 0xFF) / 255;
  final mx = [r, g, b].reduce((a, b) => a > b ? a : b);
  final mn = [r, g, b].reduce((a, b) => a < b ? a : b);
  return mx == 0 ? 0 : (mx - mn) / mx;
}

Color _darker(Color candidate, Color base) =>
    _dist(candidate, base) < 24 ? scaleRecipeColor(base, 0.78) : candidate;

Color _lift(Color c, double t) => liftRecipeColor(c, t);

int _dist(Color a, Color b) {
  final x = a.toARGB32(), y = b.toARGB32();
  final dr = (((x >> 16) & 0xFF) - ((y >> 16) & 0xFF)).abs();
  final dg = (((x >> 8) & 0xFF) - ((y >> 8) & 0xFF)).abs();
  final db = ((x & 0xFF) - (y & 0xFF)).abs();
  return dr > dg ? (dr > db ? dr : db) : (dg > db ? dg : db);
}

String _hex(Color c) {
  final v = c.toARGB32();
  String h(int n) => n.toRadixString(16).padLeft(2, '0').toUpperCase();
  return '#${h((v >> 16) & 0xFF)}${h((v >> 8) & 0xFF)}${h(v & 0xFF)}';
}

/// 像素相似度：两边都透明算一致；都实心且每通道差 ≤ 28 算一致。
double _similarity(Uint8List a, Uint8List b) {
  var same = 0;
  for (var i = 0; i < 64 * 64 * 4; i += 4) {
    final aOpaque = a[i + 3] > 0;
    final bOpaque = b[i + 3] > 0;
    if (!aOpaque && !bOpaque) {
      same++;
      continue;
    }
    if (aOpaque != bOpaque) continue;
    final dr = (a[i] - b[i]).abs();
    final dg = (a[i + 1] - b[i + 1]).abs();
    final db = (a[i + 2] - b[i + 2]).abs();
    if (dr <= 28 && dg <= 28 && db <= 28) same++;
  }
  return same / (64 * 64);
}

double _opaqueRatio(Uint8List rgba) {
  var n = 0;
  for (var i = 3; i < rgba.length; i += 4) {
    if (rgba[i] > 0) n++;
  }
  return n / (64 * 64);
}
