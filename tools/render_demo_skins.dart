// 把 tools/demo_recipes.json 的科幻/魔幻演示配方渲染成 PNG。
// 用法：flutter test tools/render_demo_skins.dart
// 输出：C:/Users/asus/WorkBuddy/2026-11-28-21-40-38/output/skin_demo/
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/skin_recipe.dart';
import 'package:mc_localizer_flutter/launcher/pixel_skin_painter.dart';

void main() {
  test('渲染科幻/魔幻演示皮肤', () async {
    final out = Directory(
      'C:/Users/asus/WorkBuddy/2026-11-28-21-40-38/output/skin_demo',
    );
    if (!out.existsSync()) out.createSync(recursive: true);
    final items = jsonDecode(
      File('tools/demo_recipes.json').readAsStringSync(),
    ) as List;
    for (final item in items) {
      final m = item as Map;
      final recipe = parseRecipeResponse(jsonEncode(m['recipe']));
      final file = m['file'] as String;
      File('${out.path}/$file').writeAsBytesSync(await paintPixelSkin(recipe));
      final cape = (m['recipe'] as Map)['cape'] as Map?;
      if (cape != null && cape['enabled'] == true) {
        File('${out.path}/${file.replaceAll('.png', '_cape.png')}')
            .writeAsBytesSync(await paintCape(recipe));
      }
      // 打印真实解析出的部位底色，确认没有回退成 head.base。
      // ignore: avoid_print
      print('$file: head=${recipe.head.base} body=${recipe.body.base} '
          'arms=${recipe.arms.base} legs=${recipe.legs.base}');
    }
  }, timeout: const Timeout(Duration(minutes: 5)));
}
