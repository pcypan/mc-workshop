// 全库扫描：改 outer.jacket 的取值，看 64×64 输出到底变不变。
//
// 判据很简单——从没被用上的字段，改它不会改变任何一个像素。
// 用来定位「外层像剪纸」到底是配额把外层删了，还是外层色根本喂不进去。
//
//   $env:SRC='build\regen\all250.json'
//   flutter test tools\outer_field_scan.dart
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/skin_recipe.dart';
import 'package:mc_localizer_flutter/launcher/pixel_skin_painter.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('outer field scan', () async {
    final src = Platform.environment['SRC'] ?? 'build/regen/all250.json';
    final outPath = Platform.environment['OUT'] ?? 'build/outer_field_scan.txt';
    final list = jsonDecode(File(src).readAsStringSync()) as List;

    var total = 0;
    var jacketChanges = 0;
    var styleChanges = 0;
    final log = StringBuffer();

    for (final e in list) {
      if (e is! Map || e['ok'] != true) continue;
      final recipe = (e['recipe'] as Map).cast<String, dynamic>();
      final name = '${e['name']}';
      total++;

      final basePng =
          await paintPixelSkin(SkinRecipe.fromJson(recipe), lockTone: true);

      // 1) 把 jacket 换成一个一定存在的异色键
      final palette = (recipe['palette'] as Map).cast<String, dynamic>();
      final altKey = palette.keys.firstWhere(
        (k) => k != 'base' && palette[k] is String,
        orElse: () => '',
      );
      if (altKey.isEmpty) continue;
      final j1 = jsonDecode(jsonEncode(recipe)) as Map;
      ((j1['outer'] as Map))['jacket'] = altKey;
      ((j1['outer'] as Map))['sleeves'] = altKey;
      final png1 =
          await paintPixelSkin(SkinRecipe.fromJson(j1.cast<String, dynamic>()),
              lockTone: true);
      final jChanged = !_same(basePng, png1);
      if (jChanged) jacketChanges++;

      // 2) 把 garmentStyle 在 open/full/panel 之间拨一下
      final j2 = jsonDecode(jsonEncode(recipe)) as Map;
      final outer2 = j2['outer'] as Map;
      final cur = '${outer2['garmentStyle'] ?? 'auto'}';
      outer2['garmentStyle'] = cur == 'open' ? 'full' : 'open';
      final png2 =
          await paintPixelSkin(SkinRecipe.fromJson(j2.cast<String, dynamic>()),
              lockTone: true);
      final sChanged = !_same(basePng, png2);
      if (sChanged) styleChanges++;

      if (!jChanged && !sChanged) {
        log.writeln('DEAD  $name  jacket=$altKey  style:$cur→${outer2['garmentStyle']}');
      }
    }

    final summary = 'total=$total  jacket_changes=$jacketChanges '
        '(${(100 * jacketChanges / total).toStringAsFixed(1)}%)  '
        'style_changes=$styleChanges '
        '(${(100 * styleChanges / total).toStringAsFixed(1)}%)';
    File(outPath).writeAsStringSync('$summary\n\n${log.toString()}');
    // ignore: avoid_print
    print(summary);
    // ignore: avoid_print
    print('dead cases: ${log.toString().split('\n').where((l) => l.startsWith('DEAD')).length}');
  }, timeout: const Timeout(Duration(minutes: 10)));
}

bool _same(List<int> a, List<int> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}
