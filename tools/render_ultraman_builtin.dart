// 用 canonical 模板重绘 assets/builtin_skins/ 下的四款奥特曼皮肤。
//
// 用法（在项目根目录执行）：
//   flutter test tools/render_ultraman_builtin.dart
//
// 为什么要单独一个脚本：奥特曼四款走的是 lib/core/recipe_generator.dart 里的
// canonical 模板，不在任何一份 *_recipes.json 里，所以
// render_builtin_recipes.dart 扫不到它们。色阶改造时这四款被漏掉了，
// 体检时它们是全库唯一颜色数只有 11–12 的皮肤。
//
// 模板文件里已补上 shading: ramp，这里只负责按模板重绘落盘。
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/recipe_generator.dart';
import 'package:mc_localizer_flutter/launcher/pixel_skin_painter.dart';

void main() {
  test('用 canonical 模板重绘内置四款奥特曼', () async {
    // 输入关键字 -> assets 里的文件名（与 manifest.json 的 file 字段一致）
    const cases = <String, String>{
      '迪迦奥特曼': 'ultraman-tiga.png',
      '赛罗奥特曼': 'ultraman-zero.png',
      '泰罗奥特曼': 'ultraman-taro.png',
      '奥特曼': 'ultraman-classic.png',
    };
    final dir = Directory('assets/builtin_skins');

    for (final entry in cases.entries) {
      final r = canonicalRecipeFor(entry.key);
      expect(r, isNotNull, reason: 'canonical 模板未命中: ${entry.key}');
      final file = File('${dir.path}/${entry.value}');
      file.writeAsBytesSync(await paintPixelSkin(r!));
      // ignore: avoid_print
      print('${entry.value} <- ${r.name} shading=${r.shading} noise=${r.noise}');
    }
  }, timeout: const Timeout(Duration(minutes: 5)));
}
