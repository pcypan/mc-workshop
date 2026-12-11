import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/recipe_generator.dart';
import 'package:mc_localizer_flutter/core/skin_recipe.dart';
import 'package:mc_localizer_flutter/launcher/pixel_skin_painter.dart';

void main() {
  test('render limb mapping samples', () async {
    for (final id in ['tshirt', 'shorts', 'frill', 'longcoat']) {
      final f = File('D:/MCWorkshop/_lm_$id.json');
      if (!f.existsSync()) continue;
      final raw = SkinRecipe.fromJson(
          jsonDecode(f.readAsStringSync()) as Map<String, dynamic>);
      final rec = normalizeRenderFields(raw);
      final png = await paintPixelSkin(rec);
      File('D:/MCWorkshop/_lm_$id.png').writeAsBytesSync(png);
      // ignore: avoid_print
      print('$id -> armStyle=${rec.outer.armStyle} legStyle=${rec.outer.legStyle} '
          'cuffStyle=${rec.outer.cuffStyle} png=${png.length}B');
    }
  });
}
