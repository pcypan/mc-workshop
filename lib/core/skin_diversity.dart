/// 同批候选的「撞脸」度量：一次出 3 张，最怕三张塌成同一张脸。
///
/// 为什么不靠模型自己拉开：模型看的是同一条提示词，第 2、3 张常常只是把
/// 第 1 张换个色号 —— 实测过一批「绿林游侠」，三张的发型 / 面部零件 / 剪影
/// 完全一致，只有披风颜色不同，用户在历史里根本分不清。
///
/// 这里做三件事，全部本地算，不调模型、不花额度：
/// 1. [measurePair] 把一对配方拆成「配色 / 头部 / 剪影」三段距离；
/// 2. [collapsedPairs] 找出低于阈值的撞脸对，供埋点与测试直读；
/// 3. [diversifyBatch] 按序保留，撞脸的逐个「推一把」（换剪影 + 转色相 +
///    拨形状档），直到与已保留的每一张都拉开。
///
/// 刻意不做的事：不重新请求模型（用户对额外调用费用敏感）、不动角色名、
/// 不碰肤色与五官色（那是「人」，转了就不是同一个角色）、不动 shading
/// 与噪点（质感一变就露馅）。
library;

import 'package:flutter/painting.dart' show Color, HSLColor;

import 'skin_family.dart' show shiftPaletteHue;
import 'skin_recipe.dart';

/// 一对候选低于这个总分就判「撞脸」。
///
/// 0.22 是拿配方实测标定的（见 `test/skin_diversity_test.dart` 的样本表）：
/// - 什么都不改 = 0；
/// - 只转 54° 色相 ≈ 0.06，只换衣服色号 ≈ 0.02；
/// - 只换发型但同族（slick→part）≈ 0.08，换到不同族（slick→long）≈ 0.20；
/// - 换族 + 转 27° 色相 ≈ 0.24，换族 + 转 54° + 拨形状档 ≈ 0.29。
///
/// 取 0.22 意味着**配色与剪影必须同时动**才算拉开：只换颜色、只换同族发型、
/// 只加面罩都会被判撞脸并继续推。再高就会开始误伤「本来就该像」的候选。
const double kSkinBatchMinDistance = 0.22;

/// 三段距离的权重：配色最容易一眼区分，剪影次之，头部零件在小尺寸下
/// 反而看不清。三者相加为 1。
const double _wPalette = 0.45;
const double _wHead = 0.35;
const double _wSilhouette = 0.20;

/// 一对配方的距离分解。三段各自 0..1，[total] 是加权和。
class SkinPairDistance {
  const SkinPairDistance({
    required this.palette,
    required this.head,
    required this.silhouette,
  });

  /// 配色差异：0 = 同色，1 = 每个色键都完全不同。
  final double palette;

  /// 头部差异：发型名、眼/嘴/面罩/疤/眉/下颌等零件，以及发长/发量/嘴宽/眼距。
  final double head;

  /// 剪影差异：发型族（短发/齐肩/长/盘发）+ 帽子 + 外套。
  final double silhouette;

  double get total =>
      (palette * _wPalette + head * _wHead + silhouette * _wSilhouette)
          .clamp(0.0, 1.0);

  bool get collapsed => total < kSkinBatchMinDistance;

  @override
  String toString() => 'pal=${palette.toStringAsFixed(2)} '
      'head=${head.toStringAsFixed(2)} '
      'sil=${silhouette.toStringAsFixed(2)} '
      'total=${total.toStringAsFixed(3)}';
}

/// 一对撞脸候选（下标来自传入列表）。
class SkinCollapsedPair {
  const SkinCollapsedPair(this.a, this.b, this.distance);

  final int a;
  final int b;
  final SkinPairDistance distance;

  @override
  String toString() => '#$a~#$b $distance';
}

/// 比较两份配方的观感距离。
SkinPairDistance measurePair(SkinRecipe a, SkinRecipe b) => SkinPairDistance(
      palette: visualPaletteDistance(a, b),
      head: headDistance(a.head, b.head),
      silhouette: silhouetteDistance(a, b),
    );

/// 观感上的配色距离 = 调色板本身（65%）+ 部位实际取到的颜色（35%）。
///
/// 只看调色板会漏掉最常发生的一种「换装」：模型两份配方给了同一套色板，
/// 但一份把 `base` 用在衣服上、另一份把 `accent` 用在衣服上。字面上一个
/// 色值都没变，成品却是绿袍换金袍。所以还要按部位把槽位解析成真实颜色
/// 比一遍。
double visualPaletteDistance(SkinRecipe a, SkinRecipe b) =>
    (paletteDistance(a.palette, b.palette) * 0.65 +
            _semanticPaletteDistance(a, b) * 0.35)
        .clamp(0.0, 1.0);

/// 按部位比较「实际涂上去的颜色」。
double _semanticPaletteDistance(SkinRecipe a, SkinRecipe b) {
  final ka = _semanticColors(a);
  final kb = _semanticColors(b);
  var sum = 0.0;
  var n = 0;
  for (final k in ka.keys) {
    n++;
    final ca = _parseHex(ka[k]);
    final cb = _parseHex(kb[k]);
    if (ca == null || cb == null) {
      if (ka[k] != kb[k]) sum += 1;
      continue;
    }
    sum += _colorDistance(ca, cb);
  }
  return n == 0 ? 0 : (sum / n).clamp(0.0, 1.0);
}

/// 部位 → 实际 hex：槽位名在调色板里查不到时原样返回（交给渲染层回退）。
Map<String, String> _semanticColors(SkinRecipe r) {
  String res(String slot) => r.palette[slot] ?? slot;
  return {
    'skin': res(r.head.base),
    'hair': res(r.head.hairHex),
    'eye': res(r.head.eye),
    'garment': res(r.body.base),
    'garmentDark': res(r.body.lower),
    'garmentLight': res(r.body.chest),
    'sleeve': res(r.arms.base),
    'pants': res(r.legs.base),
    'boots': res(r.legs.boot),
    'jacket': res(r.outer.jacket),
  };
}

/// 配色距离：按色键并集平均，缺键按「完全不同」算。
///
/// 只比 hex 字面值不够：`#2E6B4F` 与 `#2F6A50` 字面不同、看起来一模一样；
/// 反过来 `#8C3B2E` 与 `#2E3B8C` 字面相近，色相却差了 200°。
double paletteDistance(Map<String, String> a, Map<String, String> b) {
  if (a.isEmpty && b.isEmpty) return 0;
  final keys = <String>{...a.keys, ...b.keys};
  var sum = 0.0;
  for (final k in keys) {
    final ca = _parseHex(a[k]);
    final cb = _parseHex(b[k]);
    if (ca == null || cb == null) {
      if ((a[k] ?? '') != (b[k] ?? '')) sum += 1; // 一边缺 / 一边是色名
      continue;
    }
    sum += _colorDistance(ca, cb);
  }
  return (sum / keys.length).clamp(0.0, 1.0);
}

/// 头部距离：零件的「换没换」+ 形状档的「差多少」。
double headDistance(RecipeHead a, RecipeHead b) {
  var sum = 0.0;
  double same(String x, String y) => x == y ? 0.0 : 1.0;

  // 发型名 0.24：一眼能认出来的最大单一来源。
  sum += 0.24 * same(a.hairStyle, b.hairStyle);
  // 眼：名称 + 眼型 + 眼距档。
  sum += 0.10 * same(a.eyeStyle, b.eyeStyle);
  sum += 0.04 * same(a.eyeShape, b.eyeShape);
  sum += 0.04 * (a.eyeGap - b.eyeGap).abs();
  // 嘴：名称 + 宽度档。
  sum += 0.06 * same(a.mouthStyle, b.mouthStyle);
  sum += 0.03 * (a.mouthWidth - b.mouthWidth).abs().clamp(0.0, 1.0) / 2;
  // 脸型周边：眉 / 鼻 / 下颌 / 腮红 / 胡须。
  sum += 0.04 * same(a.browStyle, b.browStyle);
  sum += 0.03 * same(a.noseStyle, b.noseStyle);
  sum += 0.04 * same(a.jawStyle, b.jawStyle);
  sum += 0.02 * same(a.blushStyle, b.blushStyle);
  sum += 0.03 * same(a.beard, b.beard);
  // 面罩与疤痕：遮住半张脸的差别比换个眉形大得多。
  sum += 0.13 * same(a.maskStyle, b.maskStyle);
  sum += 0.07 * same(a.scarStyle, b.scarStyle);
  // 发长 / 发量：同一发型也会因为这两档完全不同轮廓。
  sum += 0.07 * (a.hairLength - b.hairLength).abs().clamp(0.0, 1.0);
  sum += 0.06 * (a.hairVolume - b.hairVolume).abs().clamp(0.0, 1.0) / 2;
  return sum.clamp(0.0, 1.0);
}

/// 剪影距离：发型族 + 帽子 + 外套。
///
/// 「族」而不是单个发型名，是因为 `part` 与 `partR` 只差分缝方向，
/// 远处看是同一个轮廓；把同族算成一样，才逼着真的换轮廓。
double silhouetteDistance(SkinRecipe a, SkinRecipe b) {
  var sum = 0.0;
  if (hairFamily(a.head.hairStyle) != hairFamily(b.head.hairStyle)) sum += 0.6;
  if ((a.outer.hat == 'none') != (b.outer.hat == 'none')) sum += 0.2;
  if ((a.outer.jacket == 'none') != (b.outer.jacket == 'none')) sum += 0.2;
  return sum.clamp(0.0, 1.0);
}

/// 发型族：把 20 多个发型名归成「远处看得出不同」的几类。
String hairFamily(String style) {
  const long = {'long', 'longpart', 'longpartR'};
  const mid = {'bob', 'curtain', 'side', 'wispy', 'messy'};
  const up = {'bun', 'ponytail', 'twintail', 'mohawk'};
  const short = {'crop', 'short', 'spiky', 'slick', 'bowl', 'part', 'partR',
      'bang', 'swept'};
  if (long.contains(style)) return 'long';
  if (mid.contains(style)) return 'mid';
  if (up.contains(style)) return 'up';
  if (short.contains(style)) return 'short';
  return style; // none 与未知值各自成族
}

/// 找出所有撞脸对，供埋点 / 测试看「这一批到底有多像」。
List<SkinCollapsedPair> collapsedPairs(
  List<SkinRecipe> recipes, {
  double minDistance = kSkinBatchMinDistance,
}) {
  final out = <SkinCollapsedPair>[];
  for (var i = 0; i < recipes.length; i++) {
    for (var j = i + 1; j < recipes.length; j++) {
      final d = measurePair(recipes[i], recipes[j]);
      if (d.total < minDistance) out.add(SkinCollapsedPair(i, j, d));
    }
  }
  return out;
}

/// 按序保留，撞脸的「推一把」直到和已保留的每一张都拉开。
///
/// 返回与入参等长、同序的新列表（第一张永远原样保留，它是模型给出的
/// 首选设计）。每张最多尝试 [attempts] 次；全都拉不开就退回差距最大的
/// 那一版 —— 宁可比原来稍微怪一点，也别和同批兄弟长得一模一样。
///
/// [fixed] 为 true 的下标不参与推动（例如来自预设或回炉的产物）。
List<SkinRecipe> diversifyBatch(
  List<SkinRecipe> recipes, {
  double minDistance = kSkinBatchMinDistance,
  int attempts = 6,
  Set<int> fixed = const {},
}) {
  if (recipes.length < 2) return List<SkinRecipe>.from(recipes);
  final out = <SkinRecipe>[...recipes];
  for (var i = 1; i < out.length; i++) {
    if (fixed.contains(i)) continue;
    if (_minToKept(out, i, i) >= minDistance) continue;

    SkinRecipe best = out[i];
    var bestScore = _minToKept(out, i, i);
    for (var k = 1; k <= attempts; k++) {
      final cand = nudgeForContrast(out[i], k);
      final score = _minToKept(
        [...out.sublist(0, i), cand],
        i,
        i,
      );
      if (score > bestScore) {
        best = cand;
        bestScore = score;
      }
      if (score >= minDistance) break;
    }
    out[i] = best;
  }
  return out;
}

/// 跟已保留的 [0, upto) 里每一张的最小距离（不含自己）。
double _minToKept(List<SkinRecipe> list, int upto, int self) {
  var min = 1.0;
  for (var j = 0; j < upto; j++) {
    if (j == self) continue;
    final d = measurePair(list[j], list[self]).total;
    if (d < min) min = d;
  }
  return min;
}

/// 「推一把」：第 [attempt] 次尝试的变形版本（0 = 原样）。
///
/// 三个方面同时动，且每次都错开，避免只转色相导致「三张不同颜色但同一个人」：
/// - 剪影：换到不同族的发型，按尝试次数轮换；
/// - 配色：色相平移 ±27°/54°/81°（保护肤色与五官色）；
/// - 形状档：发长/发量/眼距/嘴宽各拨一格。
SkinRecipe nudgeForContrast(SkinRecipe r, int attempt) {
  if (attempt <= 0) return r;
  final json = r.toJson();

  final style = contrastHairStyle(r.head.hairStyle, attempt);
  final hueStep = _hueSteps[(attempt - 1) % _hueSteps.length];
  final palette = shiftPaletteHue(r.palette, hueStep, attempt);

  json['palette'] = palette;
  final head = Map<String, dynamic>.from(json['head'] as Map);
  head['hairStyle'] = style;
  // 形状档往相邻档拨：不追求极端，只求「和兄弟不一样」。
  head['hairLength'] = _stepDial(_num(head['hairLength']), attempt, 0.25);
  head['hairVolume'] = _stepDial(_num(head['hairVolume']), attempt, 0.35);
  head['eyeGap'] = _stepDial(_num(head['eyeGap']), attempt, 1.0);
  head['mouthWidth'] = _stepDial(_num(head['mouthWidth']), attempt, 0.5);
  json['head'] = head;
  return SkinRecipe.fromJson(json);
}

const List<double> _hueSteps = [27, -27, 54, -54, 81, -81];

/// 换剪影：在同族之外挑一个发型，按尝试次数稳定轮换。
String contrastHairStyle(String current, int attempt) {
  final family = hairFamily(current);
  final pool = <String>[
    for (final s in _hairCycle)
      if (hairFamily(s) != family) s,
  ];
  if (pool.isEmpty) return current;
  return pool[(attempt - 1) % pool.length];
}

/// 轮换名单：按「短 → 长 → 盘 → 中」交错排，相邻两次尝试剪影差别最大。
const List<String> _hairCycle = [
  'crop', 'long', 'bun', 'bob', 'spiky', 'longpart', 'ponytail', 'curtain',
  'slick', 'twintail', 'side', 'bowl',
];

double _num(Object? v) => v is num ? v.toDouble() : 0.0;

/// 在 [value] 上按尝试次数左右拨一格，夹在 [-1, 1]。
double _stepDial(double value, int attempt, double step) {
  final dir = attempt.isOdd ? 1 : -1;
  return (value + dir * step).clamp(-1.0, 1.0);
}

Color? _parseHex(String? raw) {
  if (raw == null) return null;
  var s = raw.trim();
  if (s.startsWith('#')) s = s.substring(1);
  if (s.length == 3) s = s.split('').map((ch) => '$ch$ch').join();
  if (s.length != 6 && s.length != 8) return null;
  final v = int.tryParse(s, radix: 16);
  if (v == null) return null;
  return s.length == 6 ? Color(0xFF000000 | v) : Color(v);
}

/// 两色的感知差距：色相环 55% + 明度 30% + 饱和 15%。
double _colorDistance(Color x, Color y) {
  final a = HSLColor.fromColor(x);
  final b = HSLColor.fromColor(y);
  var dh = (a.hue - b.hue).abs();
  if (dh > 180) dh = 360 - dh;
  final dl = (a.lightness - b.lightness).abs();
  final ds = (a.saturation - b.saturation).abs();
  return (dh / 180 * 0.55 + dl * 0.30 + ds * 0.15).clamp(0.0, 1.0);
}
