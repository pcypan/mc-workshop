// 眼部特写对比图：把 detailed 眼睛与旧式 oval / narrow 眼睛放大并排，
// 直接看清「四行结构眼」到底多了什么。
//
// 用法（在项目根目录执行）：
//   flutter test tools/eye_zoom_sheet.dart
//
// 输出：build/eye_zoom.png
//
// 为什么单独做这个：整张皮肤缩到卡片大小时，眼睛只有 2x2 像素，改动的
// 差别根本看不出来；必须放大 20 倍以上才能判断「有没有变好」。
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/skin_recipe.dart';
import 'package:mc_localizer_flutter/launcher/pixel_skin_painter.dart';

const int _zoom = 22;
// 取头部正面 8x8，左右各留 1px 背景
const int _cellW = 10 * _zoom + 20;
const int _cellH = 10 * _zoom + 26;
const int _cols = 4;

void main() {
  test('眼部特写对比', () async {
    final all = <dynamic>[];
    for (final f in const [
      'tools/character_recipes.json',
      'tools/builtin_recipes.json',
      'tools/demo_recipes.json',
    ]) {
      final decoded = jsonDecode(File(f).readAsStringSync());
      all.addAll(decoded as List<dynamic>);
    }

    // 每种眼睛样式挑两张，方便横向比较
    String styleOf(Map e) =>
        (e['recipe']['head']['eyeStyle'] as String?) ?? 'oval';
    final picked = <String, List<Map>>{};
    for (final e in all) {
      final m = e as Map;
      final s = styleOf(m);
      picked.putIfAbsent(s, () => []);
      if (picked[s]!.length < 2) picked[s]!.add(m);
    }

    final pickedList = <Map>[];
    for (final s in ['oval', 'narrow', 'detailed', 'visor']) {
      pickedList.addAll(picked[s] ?? []);
    }
    // ignore: avoid_print
    print('选中样式: ${pickedList.map(styleOf).toList()}');

    final rows = (pickedList.length + _cols - 1) ~/ _cols;
    final w = _cellW * _cols;
    final h = _cellH * rows;
    final canvas = Uint8List(w * h * 4);
    for (var i = 0; i < w * h; i++) {
      canvas[i * 4] = 30;
      canvas[i * 4 + 1] = 32;
      canvas[i * 4 + 2] = 38;
      canvas[i * 4 + 3] = 255;
    }

    for (var idx = 0; idx < pickedList.length; idx++) {
      final e = pickedList[idx];
      final recipe =
          parseRecipeResponse(jsonEncode(e['recipe'] as Map));
      final png = await paintPixelSkin(recipe);
      final codec = await ui.instantiateImageCodec(png);
      final img = (await codec.getNextFrame()).image;
      final bd = await img.toByteData(format: ui.ImageByteFormat.rawRgba);
      final src = bd!.buffer.asUint8List();

      final col = idx % _cols;
      final row = idx ~/ _cols;
      // 头部正面 UV (8,8,8,8)
      for (var y = 0; y < 8; y++) {
        for (var x = 0; x < 8; x++) {
          final si = ((8 + y) * img.width + (8 + x)) * 4;
          final a = src[si + 3];
          if (a == 0) continue;
          for (var yy = 0; yy < _zoom; yy++) {
            for (var xx = 0; xx < _zoom; xx++) {
              final tx = col * _cellW + 10 + x * _zoom + xx;
              final ty = row * _cellH + 10 + y * _zoom + yy;
              final di = (ty * w + tx) * 4;
              canvas[di] = src[si];
              canvas[di + 1] = src[si + 1];
              canvas[di + 2] = src[si + 2];
              canvas[di + 3] = 255;
            }
          }
        }
      }
    }

    final buffer = await ui.ImmutableBuffer.fromUint8List(canvas);
    final desc = ui.ImageDescriptor.raw(
      buffer,
      width: w,
      height: h,
      pixelFormat: ui.PixelFormat.rgba8888,
    );
    final c2 = await desc.instantiateCodec();
    final im2 = (await c2.getNextFrame()).image;
    final out = await im2.toByteData(format: ui.ImageByteFormat.png);
    Directory('build').createSync(recursive: true);
    File('build/eye_zoom.png').writeAsBytesSync(out!.buffer.asUint8List());
    // ignore: avoid_print
    print('已写入 build/eye_zoom.png （从左到右：oval / narrow / detailed / visor）');
  });
}
