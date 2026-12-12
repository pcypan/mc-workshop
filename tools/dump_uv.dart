// 把配方集合渲染成 64×64 原图，供 uv_crop / 手工核对 UV 用。
//
// 用法：RECIPES=build/e2e/recipes.json OUTDIR=build/e2e/flat \\
//        flutter test tools/dump_uv.dart
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/skin_recipe.dart';
import 'package:mc_localizer_flutter/launcher/pixel_skin_painter.dart';

void main() {
  test('导出 64×64 原图', () async {
    final path = Platform.environment['RECIPES'] ?? 'build/e2e/recipes.json';
    final dir = Platform.environment['OUTDIR'] ?? 'build/e2e/flat';
    final raw = jsonDecode(File(path).readAsStringSync()) as List;
    Directory(dir).createSync(recursive: true);
    var n = 0;
    for (final e in raw) {
      final m = ((e as Map)['recipe'] as Map).cast<String, dynamic>();
      final r = SkinRecipe.fromJson(m);
      final png = await paintPixelSkin(r);
      final safe = r.name.replaceAll(RegExp(r'[^A-Za-z0-9]+'), '_');
      File('$dir/$safe.png').writeAsBytesSync(png);
      // ignore: avoid_print
      print('$safe.png  detail=${r.body.detail}');
      n++;
    }
    // ignore: avoid_print
    print('导出 $n 张 -> $dir');
  }, timeout: const Timeout(Duration(minutes: 5)));
}
