// hemCut 的最小复现：单份配方、四值、直接打印躯干外层正面 8×12 的像素。
//
// 为什么单独写一个：前面的对比脚本四个值洞像素完全相同，说明要么
// _applyHemCut 没生效，要么量的区域不对。最小复现能把两个可能一次分开。

import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/skin_recipe.dart';
import 'package:mc_localizer_flutter/launcher/pixel_skin_painter.dart';

void main() {
  test('hemCut 最小复现', () async {
    // 一份最小配方：外套铺满 + 明确的外层衣色
    const base = {
      'name': 'hemtest',
      'shading': 'ramp',
      'palette': {
        'skin': '#E8B89B',
        'cloth': '#3A5A8C',
        'trim': '#1A1A22',
        'boots': '#2A2018',
      },
      'head': {'base': 'skin', 'eyeStyle': 'detailed'},
      'body': {'base': 'cloth'},
      'arms': {'base': 'cloth'},
      'legs': {'base': 'cloth', 'boot': 'boots'},
      'outer': {
        'hat': 'cloth',
        'hatStyle': 'hair',
        'jacket': 'cloth',
        'sleeves': 'cloth',
        'pants': 'cloth',
        'garmentStyle': 'panel',
        'trimOutline': true,
      },
      'colorLimit': 0,
    };

    for (final cut in ['none', 'ragged', 'split', 'asym']) {
      final j = jsonDecode(jsonEncode(base)) as Map<String, dynamic>;
      (j['outer'] as Map)['hemCut'] = cut;
      final png = await paintPixelSkin(SkinRecipe.fromJson(j));
      final codec = await ui.instantiateImageCodec(png);
      final frame = await codec.getNextFrame();
      final bd = await frame.image.toByteData(format: ui.ImageByteFormat.rawRgba);
      final px = bd!.buffer.asUint8List();
      final w = frame.image.width;

      // 打印几种候选坐标，看哪个区域出现了 alpha=0
      String dump(int x0, int y0, int fw, int fh) {
        final rows = <String>[];
        var alphaZero = 0;
        for (var y = y0; y < y0 + fh; y++) {
          final sb = StringBuffer();
          for (var x = x0; x < x0 + fw; x++) {
            final o = (y * w + x) * 4;
            if (px[o + 3] < 8) {
              sb.write('.');
              alphaZero++;
            } else {
              sb.write('#');
            }
          }
          rows.add(sb.toString());
        }
        return '$alphaZero\n${rows.join('\n')}';
      }

      // ignore: avoid_print
      print('--- hemCut=$cut ---');
      final r2 = SkinRecipe.fromJson(j);
      // ignore: avoid_print
      print('  解析后: hemCut=${r2.outer.hemCut} '
          'garmentStyle=${r2.outer.garmentStyle} '
          'jacket=${r2.outer.jacket} trimOutline=${r2.outer.trimOutline}');
      // ignore: avoid_print
      print('外层躯干正面 (20,36) 8x12: ${dump(20, 36, 8, 12)}');
      // ignore: avoid_print
      print('外层躯干背面 (28,36) 8x12: ${dump(28, 36, 8, 12)}');
      // 备用：整个 jacket 块区域（(20,16) 起 32x24）
      // ignore: avoid_print
      print('jacket 块全区域 (20,16) 32x24 透明像素数: '
          '${(() {
        var n = 0;
        for (var y = 16; y < 16 + 12 + 8; y++) {
          for (var x = 20; x < 20 + 8 + 8 + 8 + 8; x++) {
            if (x >= w || y >= 64) continue;
            if (px[(y * w + x) * 4 + 3] < 8) n++;
          }
        }
        return n;
      })()}');
    }
  }, timeout: const Timeout(Duration(minutes: 5)));
}
