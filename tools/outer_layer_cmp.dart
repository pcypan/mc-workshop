// 外层同色 vs 异色对照：同一份配方，只改 outer.jacket 的取值，看 64×64 差多少。
//
// 用途：验证「像剪纸」到底是配额随机数造成的，还是 jacket=base（外层与内层同色）造成的。
//
//   $env:SRC='build\regen\all250.json'; $env:PICK='Abyssal Sovereign'; $env:ALT='charcoal,slate'
//   flutter test tools\outer_layer_cmp.dart
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/skin_recipe.dart';
import 'package:mc_localizer_flutter/launcher/pixel_skin_painter.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('outer layer compare', () async {
    final src = Platform.environment['SRC'] ?? 'build/regen/all250.json';
    final pick = Platform.environment['PICK'] ?? 'Abyssal Sovereign';
    final altRaw = Platform.environment['ALT'] ?? 'charcoal,slate';
    final outDir = Platform.environment['OUTDIR'] ?? 'build/outer_cmp';
    Directory(outDir).createSync(recursive: true);

    final list = jsonDecode(File(src).readAsStringSync()) as List;
    final entry = list.firstWhere(
      (e) => e is Map && e['ok'] == true && e['name'] == pick,
      orElse: () => null,
    );
    if (entry == null) fail('找不到配方：$pick');
    final baseJson = (entry as Map)['recipe'] as Map;

    Future<void> dump(String tag, Map json) async {
      final r = SkinRecipe.fromJson(json.cast<String, dynamic>());
      final png = await paintPixelSkin(r, lockTone: true);
      File('$outDir/${tag.replaceAll(' ', '_')}.png').writeAsBytesSync(png);
    }

    // A：原样（jacket=base，外层与内层同色）
    await dump('A_original', jsonDecode(jsonEncode(baseJson)) as Map);

    // B/C：只把 jacket / sleeves 换成异色
    for (final alt in altRaw.split(',')) {
      final k = alt.trim();
      if (k.isEmpty) continue;
      final j = jsonDecode(jsonEncode(baseJson)) as Map;
      final outer = j['outer'] as Map;
      outer['jacket'] = k;
      if (outer['sleeves'] == 'base') outer['sleeves'] = k;
      await dump('B_$k', j);
    }
    // ignore: avoid_print
    print('done -> $outDir');
  });
}
