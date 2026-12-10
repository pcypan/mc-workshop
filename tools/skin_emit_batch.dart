// 导出配方渲染的 64×64 PNG，用于离线逐像素分析。
// 用法：RECIPES=<json> OUTDIR=<dir> flutter test tools/skin_emit_batch.dart
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:mc_localizer_flutter/core/skin_recipe.dart';
import 'package:mc_localizer_flutter/launcher/pixel_skin_painter.dart';

void main() {
  test('批量导出 64×64 皮肤', () async {
    final src = Platform.environment['RECIPES'] ?? 'tools/character_recipes.json';
    final out = Platform.environment['OUTDIR'] ?? 'build/emit';
    Directory(out).createSync(recursive: true);
    final raw = jsonDecode(File(src).readAsStringSync()) as List<dynamic>;
    for (final item in raw) {
      final r = SkinRecipe.fromJson(
          ((item as Map)['recipe'] as Map).cast<String, dynamic>());
      final png = await paintPixelSkin(r);
      final safe = r.name.replaceAll(RegExp(r'[^A-Za-z0-9_.-]'), '_');
      File('$out/$safe.png').writeAsBytesSync(png);
      print('已写入 $out/$safe.png');
    }
  }, timeout: const Timeout(Duration(minutes: 5)));
}
