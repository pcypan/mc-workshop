// 限色（_limitGlobal）的稳定性守卫。
//
// 背景：限色按「整张皮肤的颜色频次」挑代表色。旧实现只按频次排序，频次相近时
// 顺序由插入顺序决定，于是上游任何微小改动都可能让「谁进代表色」整组翻掉，
// 表现为「某块衣服整体换色」。这在人工复看时会被当成「又改坏了」，实际是
// 挑选过程不稳定。
//
// 这里钉两层性质，都不做像素快照：
//   1. 同参数重复绘制必须字节相同（确定性）；
//   2. 噪声覆盖率动 0.01（0.60 → 0.61）时，色差 >48 的像素占比要低于 2%
//      —— 真人观感上这算「同一件衣服」，不算换色。
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/skin_recipe.dart';
import 'package:mc_localizer_flutter/launcher/pixel_skin_painter.dart';

Future<Uint8List> paint(SkinRecipe r) => paintPixelSkin(r);

Future<List<int>> rgba(Uint8List png) async {
  final codec = await ui.instantiateImageCodec(png);
  final frame = await codec.getNextFrame();
  final data = await frame.image.toByteData(format: ui.ImageByteFormat.rawRgba);
  return data!.buffer.asUint8List();
}

SkinRecipe firstRecipe(List raw) => parseRecipeResponse(
    jsonEncode((raw.first as Map)['recipe'] as Map<String, dynamic>));

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('同参数绘制两次字节相同（限色确定性）', () async {
    final raw = jsonDecode(
        File('tools/replacement_recipes.json').readAsStringSync()) as List;
    final r = firstRecipe(raw);
    final a = await paint(r);
    final b = await paint(r);
    expect(a.length, b.length);
    var diff = 0;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) diff++;
    }
    expect(diff, 0, reason: '同一配方两次绘制出现 $diff 字节差异');
  });

  test('噪声覆盖率微扰不引起整块换色', () async {
    final raw = jsonDecode(
        File('tools/replacement_recipes.json').readAsStringSync()) as List;
    final r = firstRecipe(raw);

    setNoiseCoverage(0.60);
    final a = await rgba(await paint(r));
    setNoiseCoverage(0.61);
    final b = await rgba(await paint(r));
    setNoiseCoverage(null);

    var tot = 0;
    var jump = 0;
    for (var i = 0; i + 3 < a.length; i += 4) {
      if (a[i + 3] == 0 && b[i + 3] == 0) continue;
      tot++;
      final d = [
        (a[i] - b[i]).abs(),
        (a[i + 1] - b[i + 1]).abs(),
        (a[i + 2] - b[i + 2]).abs(),
      ].reduce((x, y) => x > y ? x : y);
      if (d > 48) jump++;
    }
    expect(tot, greaterThan(0));
    final pct = jump / tot;
    expect(pct, lessThan(0.02),
        reason: '覆盖率 0.60→0.61 触发大跳变 ${(pct * 100).toStringAsFixed(2)}%');
  });
}
