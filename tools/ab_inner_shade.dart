// 内层明暗层次 A/B（3D 预览版）。
//
// 用法：flutter test tools/ab_inner_shade.dart
//   RECIPES=build/regen/all250.json  PICK=8  OUT=build/inner_shade_ab.png
//
// 三列：
//   1) 现状          2 阶色阶 + 量化取档（同一面只有 2 个色）
//   2) 面内连续      setColumnGradient(true)：同样的色阶，但按明度插值取色
//   3) 连续 + 分列  在此基础上把 _innerSideBias 从 1.0 提到 1.4，圆柱更明显
//
// 为什么不是加阶数：3 阶只会把「正面取哪一档」整体抬高（亮度 +6、暗像素
// -4.2pp、结构差一个数没动）。层次要的是「同一个面内部的过渡」，那是
// 量化 vs 插值的问题，不是档位数量的问题。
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

/// 平均梯度幅值（4 邻域），与 edge_density 同口径。
double _gradMean(Uint8List rgba, int w, int h) {
  double lum(int x, int y) {
    final i = (y * w + x) * 4;
    if (rgba[i + 3] < 128) return -1;
    return (0.299 * rgba[i] + 0.587 * rgba[i + 1] + 0.114 * rgba[i + 2]) / 255;
  }

  var sum = 0.0;
  var n = 0;
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      final c = lum(x, y);
      if (c < 0) continue;
      for (final d in const [[-1, 0], [1, 0], [0, -1], [0, 1]]) {
        final nx = x + d[0], ny = y + d[1];
        if (nx < 0 || ny < 0 || nx >= w || ny >= h) continue;
        final v = lum(nx, ny);
        if (v < 0) continue;
        sum += (v - c).abs();
        n++;
      }
    }
  }
  return n == 0 ? 0 : sum / n;
}

void main() {
  test('内层明暗层次 3D A/B', () async {
    final path = Platform.environment['RECIPES'] ?? 'build/regen/all250.json';
    final out = Platform.environment['OUT'] ?? 'build/inner_shade_ab.png';
    final limit = int.tryParse(Platform.environment['PICK'] ?? '8') ?? 8;
    final raw = jsonDecode(File(path).readAsStringSync()) as List;
    final chosen = <SkinRecipe>[];
    for (final item in raw) {
      if (chosen.length >= limit) break;
      final m = item as Map;
      final ok = m['ok'];
      if (ok != null && ok != true) continue;
      final rec = m['recipe'] as Map<String, dynamic>;
      // 面具/无脸角色看不出躯干层次，跳过
      chosen.add(SkinRecipe.fromJson(rec.cast<String, dynamic>()));
    }

    const cell = 220;
    const patchW = cell;
    final modes = <(String, bool, double)>[
      ('现状', false, 1.0),
      ('连续', true, 1.0),
      ('连续+1.4', true, 1.4),
    ];
    final w = patchW * modes.length;
    final h = cell * chosen.length;
    final canvas = Uint8List(w * h * 4);
    for (var i = 0; i < canvas.length; i += 4) {
      canvas[i] = 0x20;
      canvas[i + 1] = 0x22;
      canvas[i + 2] = 0x28;
      canvas[i + 3] = 0xFF;
    }

    for (var pass = 0; pass < modes.length; pass++) {
      final m = modes[pass];
      setColumnGradient(m.$2);
      setInnerSideBias(m.$3);
      for (var i = 0; i < chosen.length; i++) {
        final png = await paintPixelSkin(chosen[i]);
        final skin = await _rgba(png);
        final patch = renderOrthographic(skin, cell, cell);
        // renderOrthographic 返回 4 个视图横排（4*cell 宽），这里取第 vi 个。
        const vi = 0;
        const prow = cell * 4;
        // ignore: avoid_print
        print('${chosen[i].name}  ${m.$1}  '
            'grad=${_gradMean(skin, 64, 64).toStringAsFixed(4)}');
        final ox = pass * patchW;
        final oy = i * cell;
        for (var y = 0; y < cell; y++) {
          for (var x = 0; x < patchW; x++) {
            final si = (y * prow + vi * cell + x) * 4;
            final di = ((oy + y) * w + (ox + x)) * 4;
            canvas[di] = patch[si];
            canvas[di + 1] = patch[si + 1];
            canvas[di + 2] = patch[si + 2];
            canvas[di + 3] = 0xFF;
          }
        }
      }
    }
    setColumnGradient(false);
    setInnerSideBias(1.0);

    Directory('build').createSync(recursive: true);
    await _writePng(canvas, w, h, out);
    // ignore: avoid_print
    print('已写入 $out  ${w}x$h（1 现状 / 2 连续 / 3 连续+分列1.4）');
  }, timeout: const Timeout(Duration(minutes: 15)));
}
