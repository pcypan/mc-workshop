// 量化「_innerSkinRamp 感知 rampSteps」对画质的影响。
//
// ## 背景
//
// `_innerSkinRamp` 的 `levels` 写死 5 阶 `[0.46, 0.70, 1.00, 1.32, 1.62]`，
// 完全不看 `outer.rampSteps`。而外层 `_garmentRamp` 是按 steps 分档的（1..6）。
// 后果：`rampSteps=6` 的配方外层 6 阶、内层仍 5 阶；更糟的是内层最亮阶
// 还要被 `capLighten = 0.20 + 0.35*lum²` 夹住，中等明度也会被收。
//
// ## 测什么
//
// 对每个配方渲染两个版本：
//   A. 现状（5 阶 + capLighten）
//   B. 改后（按 rampSteps 取阶 + capLighten）
//
// 指标（口径都是踩过坑后定的）：
//   · 色数 —— colorLimit 是否仍生效（不应大幅上升）
//   · 层次 —— 相邻不透明像素对的亮度差 > 24 的占比（不能用中位数，恒为 0）
//   · 内层专门口径 —— 只统计 body/arms/legs 三个内层面的层次
//   · 近白 —— 各通道 >=240 的占比，检查是否糊白
//
// ## 为什么要分「内层专门口径」
//
// 全图层次会被头部、外层、披风稀释，而这次改的只有内层。不分区看，信号会被淹没。
//
// 用法：flutter test tools/skin_inner_ramp_audit.dart
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';

import 'package:mc_localizer_flutter/core/recipe_generator.dart';
import 'package:mc_localizer_flutter/core/skin_recipe.dart';
import 'package:mc_localizer_flutter/launcher/pixel_skin_painter.dart';

const List<String> _sources = [
  'tools/character_recipes.json',
  'tools/builtin_recipes.json',
  'tools/demo_recipes.json',
];

/// 内层三个部位在 64×64 UV 图集上的可见面（正面 + 背面）。
/// 与 `tools/skin_visible_uv.dart` 的 kVisibleSurfaces 同源，这里只取内层。
const Map<String, List<int>> _innerFaces = {
  'body.front': [20, 20, 28, 32],
  'body.back': [32, 20, 40, 32],
  'armR.front': [44, 20, 48, 32],
  'armL.front': [36, 52, 40, 64],
  'legR.front': [4, 20, 8, 32],
  'legL.front': [20, 52, 24, 64],
};

/// 外层面（overlay 层，比内层外扩 0.5 格，见 `_fillPanelFromInner` 的 `_faces`）。
///
/// **为什么必须单独量外层面**：`garmentStyle=panel` 会把内层同一面的像素
/// 原样搬过来再乘一个系数（`baseKeep * faceKeep * rowShade`）。也就是说
/// 外层的外观完全由内层决定，改内层色阶会**同时**改外层。只看内层面会漏掉
/// 一半的后果。
///
/// 坐标由 `kOuterBlocks` + `_OuterFaces` 推出（front = x+d, sideY = y+d），
/// 不是手填的估算值：
/// ```
/// body  (16,32,8,4,12) → front(20,36,8,12) back(32,36,8,12)
/// rArm  (40,32,4,4,12) → front(44,36,4,12) back(52,36,4,12)
/// lArm  (48,48,4,4,12) → front(52,52,4,12) back(60,52,4,12)
/// rLeg  ( 0,32,4,4,12) → front( 4,36,4,12) back(12,36,4,12)
/// lLeg  ( 0,48,4,4,12) → front( 4,52,4,12) back(12,52,4,12)
/// ```
const Map<String, List<int>> _outerFaces = {
  'body.front': [20, 36, 28, 48],
  'body.back': [32, 36, 40, 48],
  'armR.front': [44, 36, 48, 48],
  'armL.front': [52, 52, 56, 64],
  'legR.front': [4, 36, 8, 48],
  'legL.front': [4, 52, 8, 64],
};

class _Img {
  _Img(this.w, this.h, this.rgba);
  final int w, h;
  final Uint8List rgba;
  int _i(int x, int y) => (y * w + x) * 4;
  bool opaque(int x, int y) => rgba[_i(x, y) + 3] >= 8;
  double lum(int x, int y) {
    final i = _i(x, y);
    return 0.299 * rgba[i] + 0.587 * rgba[i + 1] + 0.114 * rgba[i + 2];
  }

  int distinctColors() {
    final s = <int>{};
    for (var i = 0; i < rgba.length; i += 4) {
      if (rgba[i + 3] < 8) continue;
      s.add((rgba[i] << 16) | (rgba[i + 1] << 8) | rgba[i + 2]);
    }
    return s.length;
  }

  double nearWhite() {
    var n = 0, t = 0;
    for (var i = 0; i < rgba.length; i += 4) {
      if (rgba[i + 3] < 8) continue;
      t++;
      if (rgba[i] >= 240 && rgba[i + 1] >= 240 && rgba[i + 2] >= 240) n++;
    }
    return t == 0 ? 0 : n / t;
  }

  /// 全图层次：相邻不透明像素对亮度差 > 24 的占比。
  double bandAll() {
    var s = 0, p = 0;
    for (var y = 0; y < h; y++) {
      for (var x = 0; x < w - 1; x++) {
        if (!opaque(x, y) || !opaque(x + 1, y)) continue;
        p++;
        if ((lum(x, y) - lum(x + 1, y)).abs() > 24) s++;
      }
    }
    return p == 0 ? 0 : s / p;
  }

  /// 内层专门层次：只统计内层可见面区域内的相邻对。
  double bandInner() => _bandIn(_innerFaces);

  /// 外层专门层次：只统计外层可见面。
  double bandOuter() => _bandIn(_outerFaces);

  /// 内层色阶**实际被用到的阶数**。
  ///
  /// 早先想从像素上数不同亮度值，口径是错的：那会把纹样、胸章、发光点
  /// 全算进去（实测恒在 13 上下，跟色阶几阶毫无关系）。
  ///
  /// 正确做法是回到 `forLight` 的映射本身：它把明度线性映射到 `0..length-1`
  /// 的档位下标。内层各部位扫过的明度范围可以直接算出来：
  ///
  /// | 部位 | 明度表达式 | 范围 |
  /// |---|---|---|
  /// | 躯干正面 | `front*centerBias + vBias`，centerBias 0.78~1.0，vBias ±0.20 | 约 0.36~0.92 |
  /// | 躯干侧面 | `side` 常数（纵向渐变另给） | 约 0.52 |
  /// | 手臂/腿 | `facing + (t-0.5)*0.20` | 约 facing±0.10 |
  ///
  /// 给定总阶数 [n]，档号 = `round(clamp(light*1.15,0,1) * (n-1))`。
  /// 把该部位的明度范围端点代入就知道它覆盖了几个档号。
  ///
  /// 返回 (躯干覆盖档数, 肢体覆盖档数)。
  static (int, int) levelsCovered(int n) {
    int span(double lo, double hi) {
      int idx(double l) {
        final t = (l * 1.15).clamp(0.0, 1.0);
        return (t * (n - 1)).round();
      }

      return idx(hi) - idx(lo) + 1;
    }

    // 躯干正面：centerBias 在 0.78~1.00，乘 front(0.72)，叠加 vBias ±0.20。
    final body = span(0.72 * 0.78 - 0.20, 0.72 * 1.00 + 0.20);
    // 肢体：facing(0.72) ± 0.10。
    final limb = span(0.72 - 0.10, 0.72 + 0.10);
    return (body, limb);
  }

  /// 某一组面区域内的相邻对层次。
  double _bandIn(Map<String, List<int>> faces) {
    var s = 0, p = 0;
    for (final r in faces.values) {
      for (var y = r[1]; y < r[3]; y++) {
        for (var x = r[0]; x < r[2] - 1; x++) {
          if (!opaque(x, y) || !opaque(x + 1, y)) continue;
          p++;
          if ((lum(x, y) - lum(x + 1, y)).abs() > 24) s++;
        }
      }
    }
    return p == 0 ? 0 : s / p;
  }
}

Future<_Img> _decode(List<int> b) async {
  final c = await ui.instantiateImageCodec(Uint8List.fromList(b));
  final f = await c.getNextFrame();
  final d = await f.image.toByteData(format: ui.ImageByteFormat.rawRgba);
  final out = _Img(f.image.width, f.image.height, d!.buffer.asUint8List());
  f.image.dispose();
  return out;
}

void main() {
  test('内层色阶感知 rampSteps 的效果审计', () async {
    final recipes = <Map<String, dynamic>>[];
    for (final src in _sources) {
      for (final item in jsonDecode(File(src).readAsStringSync()) as List) {
        recipes.add(Map<String, dynamic>.from(item as Map));
      }
    }

    // 按 rampSteps 分桶统计，才看得出「改哪些配方有收益」。
    final bySteps = <String, List<List<double>>>{};

    // 按「内层主色明度」分桶：这次的改动只影响最亮阶是否被 capLighten 夹住，
    // 而 cap 是明度的函数。不分桶看不出是不是只在某个明度段起作用。
    final byLum = <String, List<List<double>>>{};
    String lumBucket(double l) => l < 0.20
        ? '<0.20'
        : l < 0.35
            ? '0.20-0.35'
            : l < 0.50
                ? '0.35-0.50'
                : l < 0.65
                    ? '0.50-0.65'
                    : '>=0.65';

    var totalColorsA = 0.0, totalColorsB = 0.0;
    var totalBandA = 0.0, totalBandB = 0.0;
    var totalInnerA = 0.0, totalInnerB = 0.0;
    var totalNwA = 0.0, totalNwB = 0.0;
    var totalOuterA = 0.0, totalOuterB = 0.0;
    var n = 0;
    var improved = 0, worse = 0, same = 0;

    final improvedList = <String>[];
    final worseList = <String>[];
    final worstList = <List<Object>>[];

    for (final m in recipes) {
      final name = m['name'] as String;
      final recipeMap = Map<String, dynamic>.from(m['recipe'] as Map);

      // 与生产一致的链路。
      final base = normalizeRenderFields(
        ensurePatternFromDescription(
          normalizeEnumFields(
            ensureInnerDetail(parseRecipeResponse(jsonEncode(recipeMap))),
          ),
          name,
        ),
      );

      // A：现状。
      setLegacyInnerRamp(false);
      setInnerRampUsesSteps(false);
      final a = await _decode(await paintPixelSkin(base));

      // B：内层感知 rampSteps。
      setInnerRampUsesSteps(true);
      final b = await _decode(await paintPixelSkin(base));

      totalColorsA += a.distinctColors();
      totalColorsB += b.distinctColors();
      totalBandA += a.bandAll();
      totalBandB += b.bandAll();
      totalInnerA += a.bandInner();
      totalInnerB += b.bandInner();
      totalNwA += a.nearWhite();
      totalNwB += b.nearWhite();
      totalOuterA += a.bandOuter();
      totalOuterB += b.bandOuter();
      n++;

      final di = b.bandInner() - a.bandInner();
      if (di > 0.01) {
        improved++;
        improvedList.add('$name(+${(di * 100).toStringAsFixed(1)}pp)');
      } else if (di < -0.01) {
        worse++;
        worseList.add('$name(${(di * 100).toStringAsFixed(1)}pp)');
      } else {
        same++;
      }

      final steps = base.outer.rampSteps.toString();
      bySteps.putIfAbsent(steps, () => []).add([
        a.bandInner(),
        b.bandInner(),
        a.bandOuter(),
        b.bandOuter(),
        0.0,
        0.0,
      ]);

      // 内层主色明度：取 body.base 解析出的颜色，取不到就跳过该桶。
      final innerColor = base.color(base.body.base);
      if (innerColor != null) {
        final lum = 0.299 * innerColor.r +
            0.587 * innerColor.g +
            0.114 * innerColor.b;
        byLum
            .putIfAbsent(lumBucket(lum), () => [])
            .add([a.bandInner(), b.bandInner(), lum]);
        // 收集退化明细，供后面按退化幅度排序输出。
        worstList.add([
          name,
          base.outer.rampSteps,
          lum,
          a.bandInner(),
          b.bandInner(),
          a.bandOuter(),
          b.bandOuter(),
          base.outer.garmentStyle,
          base.outer.jacket,
        ]);
      }
    }

    String f(double v) => v.toStringAsFixed(4);
    // ignore: avoid_print
    print('');
    // ignore: avoid_print
    print('=== 内层色阶感知 rampSteps：改动前后对比（$n 个配方）===');
    // ignore: avoid_print
    print('色数均值      ${f(totalColorsA / n)} → ${f(totalColorsB / n)}');
    // ignore: avoid_print
    print('全图层次均值  ${f(totalBandA / n)} → ${f(totalBandB / n)}');
    // ignore: avoid_print
    print('内层层次均值  ${f(totalInnerA / n)} → ${f(totalInnerB / n)}   <- 改动目标');
    // ignore: avoid_print
    print('外层层次均值  ${f(totalOuterA / n)} → ${f(totalOuterB / n)}   <- panel 会把内层搬过去');
    // ignore: avoid_print
    print('近白均值      ${f(totalNwA / n)} → ${f(totalNwB / n)}');
    // ignore: avoid_print
    print('');
    // ignore: avoid_print
    print('内层层次：改善 $improved · 变差 $worse · 持平 $same');
    // ignore: avoid_print
    print('');
    // ignore: avoid_print
    print('按 rampSteps 分桶（只列出真正受影响的档）：');
    final keys = bySteps.keys.toList()
      ..sort((x, y) => int.parse(x).compareTo(int.parse(y)));
    for (final k in keys) {
      final list = bySteps[k]!;
      final avgA = list.map((e) => e[0]).reduce((x, y) => x + y) / list.length;
      final avgB = list.map((e) => e[1]).reduce((x, y) => x + y) / list.length;
      final delta = avgB - avgA;
      // ignore: avoid_print
      final avgOa =
          list.map((e) => e[2]).reduce((x, y) => x + y) / list.length;
      final avgOb =
          list.map((e) => e[3]).reduce((x, y) => x + y) / list.length;
      var up = 0, down = 0, flat = 0;
      for (final e in list) {
        final d = e[1] - e[0];
        if (d > 0.01) {
          up++;
        } else if (d < -0.01) {
          down++;
        } else {
          flat++;
        }
      }
      // 该档的色阶实际覆盖：躯干 / 肢体各几档。
      final covA = _Img.levelsCovered(int.parse(k));
      final lvA = '${covA.$1}/${covA.$2}';
      // ignore: avoid_print
      print('  rampSteps=$k (${list.length} 个)  内层 '
          '${f(avgA)} → ${f(avgB)}  Δ${(delta * 100).toStringAsFixed(1)}pp'
          '   外层 ${f(avgOa)} → ${f(avgOb)}'
          '   ↑$up/↓$down/=$flat'
          '   旧5阶覆盖 ${_Img.levelsCovered(5).$1}/${_Img.levelsCovered(5).$2}'
          ' 现$k 阶覆盖 $lvA');
    }

    // ignore: avoid_print
    print('');
    // ignore: avoid_print
    print('按内层主色明度分桶（capLighten 是明度的函数，看是不是只在某段起作用）：');
    const lumOrder = ['<0.20', '0.20-0.35', '0.35-0.50', '0.50-0.65', '>=0.65'];
    for (final k in lumOrder) {
      final list = byLum[k];
      if (list == null) continue;
      final avgA =
          list.map((e) => e[0]).reduce((x, y) => x + y) / list.length;
      final avgB =
          list.map((e) => e[1]).reduce((x, y) => x + y) / list.length;
      var up = 0, down = 0;
      for (final e in list) {
        final d = e[1] - e[0];
        if (d > 0.01) up++;
        if (d < -0.01) down++;
      }
      // ignore: avoid_print
      print('  L=$k (${list.length} 个)  ${f(avgA)} → ${f(avgB)}  '
          'Δ${((avgB - avgA) * 100).toStringAsFixed(1)}pp  '
          '↑$up / ↓$down');
    }

    // 只看这次真正生效的集合（6 阶 + L>=0.60），逐条列清楚，
    // 这 10 条就是改动实际影响的全部配方。
    // ignore: avoid_print
    print('\n生效集合明细（rampSteps=6 且内层 L>=0.60）：');
    final active = worstList
        .where((w) => w[1] == 6 && (w[2] as double) >= 0.60)
        .toList()
      ..sort((x, y) => (y[4] as double).compareTo(x[4] as double));
    for (final w in active) {
      final d = (w[4] as double) - (w[3] as double);
      // ignore: avoid_print
      print('  ${(w[0] as String).padRight(24)} L=${(w[2] as double).toStringAsFixed(3)}'
          '  内层 ${f(w[3] as double)}→${f(w[4] as double)}'
          '  ${d >= 0 ? '+' : ''}${(d * 100).toStringAsFixed(1)}pp'
          '  外层 ${f(w[5] as double)}→${f(w[6] as double)}');
    }

    if (improvedList.isNotEmpty && improvedList.length <= 20) {
      // ignore: avoid_print
      print('\n改善名单：${improvedList.join(', ')}');
    }
    if (worseList.isNotEmpty) {
      // ignore: avoid_print
      print('\n变差名单（${worseList.length}）：${worseList.take(15).join(', ')}');
    }

    // 对退化最严重的几个做明细：看它们的 rampSteps / 明度 / cap 值，
    // 判断退化是不是集中在某个可解释的组合上。
    // ignore: avoid_print
    print('\n变化最极端明细（配方 · rampSteps · 内层明度 · capLighten · 内层层次）：');
    // 排序：按内层层次「变化幅度」降序，正负都收，这样头尾都能看出极端值。
    // 早先写成了按 (y-x) 排序，把最大改善当成了最大退化，误读了一轮。
    worstList.sort((x, y) {
      final dx = (x[4] as double) - (x[3] as double);
      final dy = (y[4] as double) - (y[3] as double);
      return dy.abs().compareTo(dx.abs());
    });
    for (final w in worstList.take(12)) {
      // ignore: avoid_print
      print('  ${w[0]}  steps=${w[1]}  L=${(w[2] as double).toStringAsFixed(3)}  '
          'cap=${((0.20 + 0.35 * (w[2] as double) * (w[2] as double))).toStringAsFixed(3)}  '
          '内层 ${f(w[3] as double)}→${f(w[4] as double)}  '
          '外层 ${f(w[5] as double)}→${f(w[6] as double)}'
          '  style=${w[7]}/${w[8]}');
    }

    // 恢复生产默认（B 版，感知 rampSteps）。
    setInnerRampUsesSteps(true);
    expect(n, greaterThan(0));
  }, timeout: const Timeout(Duration(minutes: 20)));
}
