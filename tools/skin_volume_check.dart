// 体积感量化：改动前后，内层区域的「面内明暗跨度」是否还在。
//
// 源码里记过的教训是「拉宽色阶 → 整组对比度偏高 → 失去个体差异」。
// 这次改的是**提亮上限**，风险相反：可能把深色内层压成一块死板。
// 所以要量的是两个数：
//   1. 面内明度跨度（同一面内最亮与最暗的差）—— 塌了就是死板；
//   2. 面间明度差（正面 vs 侧面）—— 塌了就是没有体积。
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/skin_recipe.dart';
import 'package:mc_localizer_flutter/launcher/pixel_skin_painter.dart';
import 'skin_visible_uv.dart';

Future<Uint8List> _rgba(Uint8List png) async {
  final codec = await ui.instantiateImageCodec(png);
  final img = (await codec.getNextFrame()).image;
  final bd = await img.toByteData(format: ui.ImageByteFormat.rawRgba);
  return bd!.buffer.asUint8List();
}

double _lum(int r, int g, int b) => 0.2126 * r + 0.7152 * g + 0.0722 * b;

/// 某面内明度跨度：p90 - p10（抗噪，避免单像素极值干扰）。
double _span(Uint8List d, List<int> s) {
  final vals = <double>[];
  for (var y = s[1]; y < s[1] + s[3]; y++) {
    for (var x = s[0]; x < s[0] + s[2]; x++) {
      final i = (y * 64 + x) * 4;
      if (d[i + 3] == 0) continue;
      vals.add(_lum(d[i], d[i + 1], d[i + 2]));
    }
  }
  if (vals.length < 4) return 0;
  vals.sort();
  return vals[((vals.length - 1) * .9).floor()] - vals[((vals.length - 1) * .1).floor()];
}

double _mean(Uint8List d, List<int> s) {
  var sum = 0.0, n = 0;
  for (var y = s[1]; y < s[1] + s[3]; y++) {
    for (var x = s[0]; x < s[0] + s[2]; x++) {
      final i = (y * 64 + x) * 4;
      if (d[i + 3] == 0) continue;
      sum += _lum(d[i], d[i + 1], d[i + 2]);
      n++;
    }
  }
  return n == 0 ? 0 : sum / n;
}

void main() {
  test('体积感量化：改动前后对比', () async {
    final raw = jsonDecode(File('tools/character_recipes.json').readAsStringSync()) as List;
    final recipes = <SkinRecipe>[];
    for (final item in raw) {
      recipes.add(SkinRecipe.fromJson(((item as Map)['recipe'] as Map).cast<String, dynamic>()));
    }

    Future<Map<String, List<double>>> measure(bool legacy) async {
      setLegacyInnerRamp(legacy);
      final spanBody = <double>[];
      final contrast = <double>[];
      final lumBody = <double>[];
      for (final r in recipes) {
        final d = await _rgba(await paintPixelSkin(r));
        final surfs = kVisibleSurfaces['body']!;
        final front = surfs[0];
        final left = surfs[2];
        spanBody.add(_span(d, front));
        final f = _mean(d, front);
        final l = _mean(d, left);
        if (math.max(f, l) > 1) contrast.add(math.min(f, l) / math.max(f, l));
        lumBody.add(f);
      }
      setLegacyInnerRamp(false);
      return {'span': spanBody, 'contrast': contrast, 'lum': lumBody};
    }

    final old = await measure(true);
    final neu = await measure(false);

    void report(String label, Map<String, List<double>> m) {
      for (final k in ['span', 'contrast', 'lum']) {
        final v = m[k]!..sort();
        if (v.isEmpty) continue;
        String q(double p) => v[((v.length - 1) * p).floor()].toStringAsFixed(1);
        print('  $label $k: p10=${q(.1)} 中位=${q(.5)} p90=${q(.9)}');
      }
    }

    print('躯干正面/侧面（${recipes.length} 个配方）：');
    report('旧', old);
    report('新', neu);

    // 个体差异：面内跨度的离散度（标准差）——塌了说明所有皮肤一个样
    double sd(List<double> v) {
      final m = v.reduce((a, b) => a + b) / v.length;
      return math.sqrt(v.map((e) => (e - m) * (e - m)).reduce((a, b) => a + b) / v.length);
    }

    print('\n个体差异（面内跨度标准差）：旧 ${sd(old['span']!).toStringAsFixed(2)} '
        '→ 新 ${sd(neu['span']!).toStringAsFixed(2)}');
    print('整体亮度中位：旧 ${(old['lum']!.reduce((a, b) => a + b) / old['lum']!.length).toStringAsFixed(1)} '
        '→ 新 ${(neu['lum']!.reduce((a, b) => a + b) / neu['lum']!.length).toStringAsFixed(1)}');
  }, timeout: const Timeout(Duration(minutes: 12)));
}
