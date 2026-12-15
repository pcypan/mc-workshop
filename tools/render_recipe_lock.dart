// 把一份配方 JSON 按「参考图模式」重绘成 64×64 PNG（不调任何接口）。
//
// 用法：$env:SRC='build\skin_ref\ultraman_refined.json'
//      $env:OUT='build\skin_ref\ultraman_ref.png'
//      flutter test tools\render_recipe_lock.dart
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/skin_recipe.dart';
import 'package:mc_localizer_flutter/launcher/pixel_skin_painter.dart';

void main() {
  test('配方 → 参考图模式重绘', () async {
    final src = Platform.environment['SRC'] ?? '';
    final out = Platform.environment['OUT'] ?? '';
    if (src.isEmpty || out.isEmpty) fail('缺少 SRC / OUT');
    final recipe = SkinRecipe.fromJson(
        jsonDecode(File(src).readAsStringSync()) as Map<String, dynamic>);
    final png = await paintPixelSkin(recipe, lockTone: true, lockOuter: true);
    File(out).writeAsBytesSync(png);
    // ignore: avoid_print
    print('wrote $out (${png.length} bytes)');
  }, timeout: const Timeout(Duration(minutes: 3)));
}