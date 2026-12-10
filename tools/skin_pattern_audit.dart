// 评估花纹色自动选取的实际效果：新选的色是否真比原来的「更可见」。
//
// 判据不是打分本身（那是选色的依据，自证循环），而是**独立测量渲染结果**。
//
// **测量口径与其局限（实测校准过，别当成绝对判据）**：
//   · 亮度对比占比 —— 全图中「差值 > 24 的相邻不透明像素对」占比；
//   · 色度对比占比 —— 全图中「色相角差 > 30° 或饱和度差 > 0.25」的相邻对占比；
//   · 对比强度 —— 只对真有差值的相邻对求平均差值。
//
// 三者都是**全图**统计，所以有一条固有偏差：花纹换成更深的颜色时，整身
// 平均亮度被压低，其它部位的可辨对比会跟着掉一点，即使花纹本身更醒目。
// 实测 4 条被记为「变模糊」的配方（Jade Colossus 等）都属于这种情形——
// 底色亮绿、花纹由金黄换成深紫，色相偏了 145°，肉眼其实更跳，但全图
// 亮度口径判它变糊。因此**这个脚本用于横向体检与防全局退化，不能用来
// 给单条配方下结论**。
//
// 当前实测结论（107 条启用纹样且配色改变的配方）：
//   亮度对比占比 31.1% → 31.5%，色度对比占比 17.6% → 17.6%，强度 65.0 → 65.7
//   逐条：持平 97 / 变清晰 6 / 变模糊 4
// → 整体持平略升。说明原来「全部 accent2」虽僵化，但多数配方里模型本来就
//   挑得不错；本次改动的真实收益是**去掉一个恒定输出、释放 token 预算**，
//   并纠正少数模型选错的配方，而不是普遍提升画质。
//
// 用法：flutter test tools/skin_pattern_audit.dart
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';

import 'package:mc_localizer_flutter/core/recipe_generator.dart';
import 'package:mc_localizer_flutter/core/skin_recipe.dart';
import 'package:mc_localizer_flutter/launcher/pixel_skin_painter.dart';

const List<String> _sources = [
  'tools/character_recipes.json',
  'tools/builtin_recipes.json',
  'tools/demo_recipes.json',
  'tools/stress_recipes.json',
];

void main() {
  test('花纹色自动选取效果审计', () async {
    final before = <_PatternMetrics>[];
    final after = <_PatternMetrics>[];
    final names = <String>[];
    final colors = <String>[];
    final winners = <String, int>{};

    for (final src in _sources) {
      final raw = jsonDecode(File(src).readAsStringSync()) as List<dynamic>;
      for (final item in raw) {
        final map = ((item as Map)['recipe'] as Map).cast<String, dynamic>();
        final b = SkinRecipe.fromJson(map);
        final a = normalizeRenderFields(b);

        // 只统计至少有一个部位启用了纹样、且配色确实变了的配方
        var changed = false;
        final bits = <String>[];
        for (final part in ['body', 'arms', 'legs']) {
          if (_pat(b, part) == 'none') continue;
          final oldColor = _pc(b, part);
          final newColor = _pc(a, part);
          if (oldColor != newColor) {
            changed = true;
            bits.add('$part $oldColor→$newColor');
            winners[newColor] = (winners[newColor] ?? 0) + 1;
          }
        }
        if (!changed) continue;

        final mb = await _patternDelta(b);
        final ma = await _patternDelta(a);
        if (mb != null && ma != null) {
          before.add(mb);
          after.add(ma);
          names.add(b.name);
          colors.add(bits.join(', '));
        }
      }
    }

    double meanRatio(List<_PatternMetrics> xs) => xs.isEmpty
        ? 0
        : xs.map((e) => e.contrastRatio).reduce((p, q) => p + q) / xs.length;
    double meanChroma(List<_PatternMetrics> xs) => xs.isEmpty
        ? 0
        : xs.map((e) => e.chromaRatio).reduce((p, q) => p + q) / xs.length;
    double meanIntensity(List<_PatternMetrics> xs) => xs.isEmpty
        ? 0
        : xs.map((e) => e.meanNonZero).reduce((p, q) => p + q) / xs.length;

    // ignore: avoid_print
    print('=== 花纹色自动选取效果审计 ===');
    // ignore: avoid_print
    print('参与评估的配方数：${before.length}');
    // ignore: avoid_print
    print('旧色：亮度对比占比 '
        '${(meanRatio(before) * 100).toStringAsFixed(1)}%'
        ' / 色度对比占比 ${(meanChroma(before) * 100).toStringAsFixed(1)}%'
        ' / 对比强度 ${meanIntensity(before).toStringAsFixed(1)}');
    // ignore: avoid_print
    print('新色：亮度对比占比 '
        '${(meanRatio(after) * 100).toStringAsFixed(1)}%'
        ' / 色度对比占比 ${(meanChroma(after) * 100).toStringAsFixed(1)}%'
        ' / 对比强度 ${meanIntensity(after).toStringAsFixed(1)}');

    final tally = <String, int>{};
    final degraded = <String>[];
    for (var i = 0; i < before.length && i < after.length; i++) {
      final d = after[i].contrastRatio - before[i].contrastRatio;
      // 占比差异 3 个百分点以内视作持平（64×64 上就是几个像素的事）
      final k = d > 0.03 ? '变清晰' : (d < -0.03 ? '变模糊' : '基本持平');
      tally[k] = (tally[k] ?? 0) + 1;
      if (k == '变模糊') {
        degraded.add('${names[i]}  '
            '${(before[i].contrastRatio * 100).toStringAsFixed(1)}% → '
            '${(after[i].contrastRatio * 100).toStringAsFixed(1)}%  '
            '${colors[i]}');
      }
    }
    // ignore: avoid_print
    print('逐条对比（按可辨对比占比，±3pp 内算持平）：$tally');
    for (final line in degraded) {
      // ignore: avoid_print
      print('  ↓ $line');
    }
    // ignore: avoid_print
    print('新花纹色分布（按部位计数）：$winners');

    // 核心断言：不能让花纹整体更看不清。
    expect(meanRatio(after), greaterThanOrEqualTo(meanRatio(before) - 0.02),
        reason: '自动挑色后花纹可辨对比不应整体下降超过 2 个百分点');
    expect(meanIntensity(after),
        greaterThanOrEqualTo(meanIntensity(before) - 1),
        reason: '花纹对比强度不应整体减弱');
    expect(tally['变模糊'] ?? 0, lessThanOrEqualTo(tally['变清晰'] ?? 0),
        reason: '变模糊的条数不应多于变清晰的条数');
  }, timeout: const Timeout(Duration(minutes: 10)));
}

String _pat(SkinRecipe r, String part) {
  switch (part) {
    case 'body':
      return r.body.pattern;
    case 'arms':
      return r.arms.pattern;
    default:
      return r.legs.pattern;
  }
}

String _pc(SkinRecipe r, String part) {
  switch (part) {
    case 'body':
      return r.body.patternColor;
    case 'arms':
      return r.arms.patternColor;
    default:
      return r.legs.patternColor;
  }
}

/// 统计「花纹对比强度」：只看**不透明像素之间**的相邻亮度差，跳过透明边界。
///
/// 口径修正（重要）：不能取中位数。实测同一色块内部相邻像素差值为 0，
/// 而 64×64 皮肤里超过一半的相邻对都属于色块内部，中位数必然恒等于 0，
/// 对花纹强弱完全无感。正确口径有两条：
///   · `contrastRatio` —— 差值 > 24（肉眼可辨为不同色）的相邻对占比，
///     直接回答「花纹跳不跳得出来」；
///   · `meanNonZero` —— 只对真有差值的相邻对求均值，衡量对比的强度。
/// 两者一起看：占比升而强度不降，才是真的更清晰。
Future<_PatternMetrics?> _patternDelta(SkinRecipe r) async {
  final png = await paintPixelSkin(r);
  final codec = await ui.instantiateImageCodec(png);
  final frame = await codec.getNextFrame();
  final img = frame.image;
  final data = await img.toByteData(format: ui.ImageByteFormat.rawRgba);
  if (data == null) return null;
  final w = img.width;
  final h = img.height;

  double lum(int x, int y) {
    final i = (y * w + x) * 4;
    return 0.2126 * data.getUint8(i) +
        0.7152 * data.getUint8(i + 1) +
        0.0722 * data.getUint8(i + 2);
  }

  int alpha(int x, int y) => data.getUint8((y * w + x) * 4 + 3);

  /// 返回 (色相角 0–360, 饱和度 0–1)
  (double, double) chroma(int x, int y) {
    final i = (y * w + x) * 4;
    final r = data.getUint8(i) / 255.0;
    final g = data.getUint8(i + 1) / 255.0;
    final b = data.getUint8(i + 2) / 255.0;
    final mx = [r, g, b].reduce((p, q) => p > q ? p : q);
    final mn = [r, g, b].reduce((p, q) => p < q ? p : q);
    final d = mx - mn;
    final s = mx <= 0 ? 0.0 : d / mx;
    if (d <= 0) return (0.0, s);
    double h;
    if (mx == r) {
      h = 60 * (((g - b) / d) % 6);
    } else if (mx == g) {
      h = 60 * (((b - r) / d) + 2);
    } else {
      h = 60 * (((r - g) / d) + 4);
    }
    return (h < 0 ? h + 360 : h, s);
  }

  var pairs = 0;
  var strong = 0;
  var strongChroma = 0;
  var sumNonZero = 0.0;
  var countNonZero = 0;
  for (var y = 0; y < h; y++) {
    for (var x = 1; x < w; x++) {
      // 透明像素不参与：那里的高对比是「有无」，不是花纹。
      if (alpha(x, y) <= 8 || alpha(x - 1, y) <= 8) continue;
      pairs++;
      final d = (lum(x, y) - lum(x - 1, y)).abs();
      if (d > 0.5) {
        sumNonZero += d;
        countNonZero++;
      }
      if (d > 24) strong++;

      // 色度口径：色相角差或饱和度差达标即算「色上看得出来」。
      final (h1, s1) = chroma(x, y);
      final (h2, s2) = chroma(x - 1, y);
      var hd = (h1 - h2).abs();
      if (hd > 180) hd = 360 - hd;
      if (hd > 30 || (s1 - s2).abs() > 0.25) strongChroma++;
    }
  }
  if (pairs == 0) return null;
  return _PatternMetrics(
    contrastRatio: strong / pairs,
    meanNonZero: countNonZero == 0 ? 0 : sumNonZero / countNonZero,
    chromaRatio: strongChroma / pairs,
  );
}

class _PatternMetrics {
  const _PatternMetrics({
    required this.contrastRatio,
    required this.meanNonZero,
    required this.chromaRatio,
  });

  /// 差值 > 24 的相邻像素对占比（0–1）。衡量「亮度上看得出来」。
  final double contrastRatio;

  /// 有差值的相邻对的平均差值。
  final double meanNonZero;

  /// **色相/饱和度上**可辨的相邻对占比（0–1）。
  ///
  /// 为什么需要第二个口径：只看亮度差会系统性低估深色花纹。`Jade Colossus`
  /// 底色 #4A8A3A 亮绿、花纹从金黄 #C8A028 换成深紫 #5A2A7A，亮度差变小
  /// （深紫偏暗），但色相偏了 145°，肉眼其实更醒目。只用亮度口径会误判成
  /// 「变糊」。这里按「色相角差 > 30° 或饱和度差 > 0.25」判定色度可辨，
  /// 与亮度口径交叉验证。
  final double chromaRatio;
}
