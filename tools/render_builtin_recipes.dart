// 用 v7 皮肤生成器按配方重绘 42 张内置原创皮肤（含 9 张披风）。
//
// 用法（在项目根目录执行）：
//   flutter test tools/render_builtin_recipes.dart
//
// 配方是唯一数据源，见同目录的 builtin_recipes.json；改完配方重跑本脚本即可
// 覆盖 assets/builtin_skins/ 下对应的 PNG。文件名与清单里的 file 字段一致。
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/skin_recipe.dart';
import 'package:mc_localizer_flutter/launcher/pixel_skin_painter.dart';

void main() {
  test('按配方重绘内置原创皮肤与披风', () async {
    final dir = Directory('assets/builtin_skins');
    final recipes = jsonDecode(
      File('tools/builtin_recipes.json').readAsStringSync(),
    ) as List;

    for (final item in recipes) {
      final m = item as Map;
      final recipeMap = m['recipe'] as Map;
      final recipe = parseRecipeResponse(jsonEncode(recipeMap));
      final file = m['file'] as String;
      File('${dir.path}/$file').writeAsBytesSync(await paintPixelSkin(recipe));

      final cape = recipeMap['cape'] as Map?;
      if (cape != null && cape['enabled'] == true) {
        final capeFile = file.replaceAll('.png', '_cape.png');
        File('${dir.path}/$capeFile').writeAsBytesSync(await paintCape(recipe));
      }
    }
  }, timeout: const Timeout(Duration(minutes: 5)));
}
