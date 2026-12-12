// 色阶自造（微变体）A/B：左列关闭，右列按 45% 覆盖率加 1~2 级明度微扰。
//
// 用法：flutter test tools/ab_micro.dart
//   RECIPES=build/regen/new5.json（默认）
//
// 目的：验证「精确色数 27 vs 真人 91」的差距能不能靠绘制器自造色阶补上，
// 以及补上之后是变"有细节"还是变"脏"。数字看 uniq，观感看这张图。
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/skin_recipe.dart';
import 'package:mc_localizer_flutter/launcher/pixel_skin_painter.dart';

import 'skin_3d_preview.dart' show renderOrthographic;

Future<Uint8List> _rgba(Uint8List png) async {
  final codec = await ui.instantiateImageCodec(png);
  final img = (await codec.getNextFrame()).image;
  final bd = await img.toByteData(format: ui.ImageByteFormat.rawRgba);
  return bd!.buffer.asUint8List();
}

Future<void> _writePng(Uint8List rgba, int w, int h, String path) async {
  final buf = await ui.ImmutableBuffer.fromUint8List(rgba);
  final desc = ui.ImageDescriptor.raw(buf,
      width: w, height: h, pixelFormat: ui.PixelFormat.rgba8888);
  final codec = await desc.instantiateCodec();
  final img = (await codec.getNextFrame()).image;
  final png = await img.toByteData(format: ui.ImageByteFormat.png);
  File(path).writeAsBytesSync(png!.buffer.asUint8List());
}

int _uniq(Uint8List rgba) {
  final s = <int>{};
  for (var i = 0; i < rgba.length; i += 4) {
    if (rgba[i + 3] < 128) continue;
    s.add((rgba[i] << 16) | (rgba[i + 1] << 8) | rgba[i + 2]);
  }
  return s.length;
}

void main() {
  test('微变体 A/B', () async {
    final path = Platform.environment['RECIPES'] ?? 'build/regen/new5.json';
    final out = Platform.environment['OUT'] ?? 'build/preview_ab_micro.png';
    final cov = double.parse(Platform.environment['COV'] ?? '0.45');
    final raw = jsonDecode(File(path).readAsStringSync()) as List;
    final chosen = [
      for (final item in raw)
        SkinRecipe.fromJson(
            ((item as Map)['recipe'] as Map).cast<String, dynamic>())
    ];

    const cell = 200;
    const patchW = cell * 4;
    const cols = 2;
    final w = patchW * cols;
    final h = cell * chosen.length;

    final canvas = Uint8List(w * h * 4);
    for (var i = 0; i < canvas.length; i += 4) {
      canvas[i] = 0x20;
      canvas[i + 1] = 0x22;
      canvas[i + 2] = 0x28;
      canvas[i + 3] = 0xFF;
    }

    for (var pass = 0; pass < 2; pass++) {
      setMicroVariant(pass == 0 ? 0.0 : cov);
      for (var i = 0; i < chosen.length; i++) {
        final png = await paintPixelSkin(chosen[i]);
        final skin = await _rgba(png);
        final patch = renderOrthographic(skin, cell, cell);
        // ignore: avoid_print
        print('${chosen[i].name}  micro=${pass == 0 ? "off" : cov}  '
            'uniq=${_uniq(skin)}');
        final ox = pass * patchW;
        final oy = i * cell;
        for (var y = 0; y < cell; y++) {
          for (var x = 0; x < patchW; x++) {
            final si = (y * patchW + x) * 4;
            final di = ((oy + y) * w + (ox + x)) * 4;
            canvas[di] = patch[si];
            canvas[di + 1] = patch[si + 1];
            canvas[di + 2] = patch[si + 2];
            canvas[di + 3] = 0xFF;
          }
        }
      }
    }
    setMicroVariant(null);

    Directory('build').createSync(recursive: true);
    await _writePng(canvas, w, h, out);
    // ignore: avoid_print
    print('已写入 $out  ${w}x$h（左关 / 右开 $cov）');
  }, timeout: const Timeout(Duration(minutes: 10)));
}
