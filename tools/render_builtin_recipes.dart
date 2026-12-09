// 按配方重绘全部内置原创皮肤与披风（42 张常规 + 8 张演示 + 146 张知名角色演绎，
// 披风随配方自动生成）。
//
// 用法（在项目根目录执行）：
//   flutter test tools/render_builtin_recipes.dart
//
// 配方是唯一数据源，见同目录的三份 JSON：
//   builtin_recipes.json   —— 42 张首轮四分类原创皮肤
//   demo_recipes.json      —— 8 张科幻/魔幻演示皮肤（含 5 张披风）
//   character_recipes.json —— 146 张「知名角色原创演绎」皮肤（由
//                             tools/gen_character_recipes.py 生成）
// 改完配方重跑本脚本即可覆盖 assets/builtin_skins/ 下对应的 PNG。
// 三份配方都要渲染：demo_recipes 里的披风若不跑会一直停留在旧 UV 面。
// 文件名与清单里的 file 字段一致。
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/skin_recipe.dart';
import 'package:mc_localizer_flutter/launcher/pixel_skin_painter.dart';

void main() {
  test('按配方重绘内置原创皮肤与披风', () async {
    final dir = Directory('assets/builtin_skins');
    final files = <String>[
      'tools/builtin_recipes.json',
      'tools/demo_recipes.json',
      'tools/character_recipes.json',
    ];
    final recipes = <dynamic>[];
    for (final f in files) {
      recipes.addAll(jsonDecode(File(f).readAsStringSync()) as List);
    }

    var painted = 0;
    var capes = 0;
    for (final item in recipes) {
      final m = item as Map;
      final recipeMap = m['recipe'] as Map;
      final recipe = parseRecipeResponse(jsonEncode(recipeMap));
      final file = m['file'] as String;
      File('${dir.path}/$file').writeAsBytesSync(await paintPixelSkin(recipe));
      painted++;

      final cape = recipeMap['cape'] as Map?;
      if (cape != null && cape['enabled'] == true) {
        final capeFile = file.replaceAll('.png', '_cape.png');
        File('${dir.path}/$capeFile').writeAsBytesSync(await paintCape(recipe));
        capes++;
      }
    }
    // 打一行汇总，方便判断是否漏渲染。
    // ignore: avoid_print
    print('已渲染皮肤 $painted 张（其中披风 $capes 张）');
  }, timeout: const Timeout(Duration(minutes: 10)));
}
