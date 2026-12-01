// 用 canonical 模板渲染四款奥特曼皮肤，验证 v9 标准造型。
// 用法：flutter test tools/render_ultraman_demo.dart
// 输出：C:/Users/asus/WorkBuddy/2026-11-28-21-40-38/output/ultraman_demo/
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/recipe_generator.dart';
import 'package:mc_localizer_flutter/launcher/pixel_skin_painter.dart';

void main() {
  test('渲染四款奥特曼 canonical 皮肤', () async {
    final out = Directory(
      'C:/Users/asus/WorkBuddy/2026-11-28-21-40-38/output/ultraman_demo',
    );
    if (!out.existsSync()) out.createSync(recursive: true);
    const cases = <String, String>{
      'tiga': '迪迦奥特曼',
      'zero': '赛罗奥特曼',
      'taro': '泰罗奥特曼',
      'ultraman': '奥特曼',
    };
    for (final entry in cases.entries) {
      final r = canonicalRecipeFor(entry.value)!;
      File('${out.path}/${entry.key}.png')
          .writeAsBytesSync(await paintPixelSkin(r));
      // ignore: avoid_print
      print('${entry.key}: ${r.name} crest=${r.head.crestStyle} '
          'gem=${r.head.foreheadGem} emblem=${r.body.emblem}');
    }
  }, timeout: const Timeout(Duration(minutes: 5)));
}
