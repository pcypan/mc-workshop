// 量一下锁盘颗粒到底改了多少像素：0.00 / 0.30 / 0.45 / 0.60 四次烘焙互比。
// 用法：flutter test tools/lock_grain_diff.dart
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/skin_recipe.dart';
import 'package:mc_localizer_flutter/launcher/pixel_skin_painter.dart';

void main() {
  test('锁盘颗粒改动量', () async {
    final raw = jsonDecode(
        File('tools/character_recipes.json').readAsStringSync()) as List;
    final m = raw.firstWhere(
        (e) => (e as Map)['file'] == 'dragonball-warrior.png') as Map;
    final recipeMap = (m['recipe'] as Map).cast<String, dynamic>();
    final recipe = parseRecipeResponse(jsonEncode(recipeMap));

    setNoisePaletteLocked(false);
    final base = await _rgba(await paintPixelSkin(recipe));
    final res = <String>[];
    for (final g in [0.30, 0.45, 0.60]) {
      setNoisePaletteLocked(true);
      setLockGrainCoverage(g);
      final px = await _rgba(await paintPixelSkin(recipe));
      var n = 0, maxd = 0;
      for (var i = 0; i + 3 < base.length; i += 4) {
        final d = (base[i] - px[i]).abs() +
            (base[i + 1] - px[i + 1]).abs() +
            (base[i + 2] - px[i + 2]).abs();
        if (d > 0) {
          n++;
          if (d > maxd) maxd = d;
        }
      }
      res.add('grain=${g.toStringAsFixed(2)} 改动 $n 像素，最大通道差 $maxd');
    }
    setNoisePaletteLocked(null);
    setLockGrainCoverage(null);
    for (final s in res) {
      // ignore: avoid_print
      print(s);
    }
  }, timeout: const Timeout(Duration(minutes: 5)));
}

Future<Uint8List> _rgba(Uint8List png) async {
  final im = (await (await ui.instantiateImageCodec(png)).getNextFrame()).image;
  final d = (await im.toByteData(format: ui.ImageByteFormat.rawRgba))!
      .buffer
      .asUint8List();
  im.dispose();
  return d;
}
