// 把我们的配方直接画成 64×64 PNG，供 skin_pixelskin_compare.dart 使用。
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:mc_localizer_flutter/core/skin_recipe.dart';
import 'package:mc_localizer_flutter/launcher/pixel_skin_painter.dart';

void main() {
  test('导出我们的 64×64 皮肤', () async {
    final raw = jsonDecode(File('build/ps/ours_recipe.json').readAsStringSync())
        as List<dynamic>;
    final recipe = SkinRecipe.fromJson(
        (raw.first as Map).cast<String, dynamic>()['recipe']
            as Map<String, dynamic>);
    final png = await paintPixelSkin(recipe);
    File('build/ps/ours.png').writeAsBytesSync(png);
    print('已写入 build/ps/ours.png (${png.length} bytes)');
  });
}
