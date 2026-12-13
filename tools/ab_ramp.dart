// 外层色阶倍率 A/B：同一批角色，左列 1 倍（现状 5 档），右列 2 倍（9 档）。
//
// 用法：flutter test tools/ab_ramp.dart
//   RECIPES=build/regen/daily.json（默认）  PICK=前 N 条  OUT=build/preview_ab_ramp.png
//
// 为什么做这个对照：Sobel 统计显示自研皮肤相邻像素灰度差中位 0.39~0.50、
// 真人 0.19，差 2~2.6 倍。色相族与彩色占比换题材后已进真人区间，剩下的唯一
// 差距就是外层每档跳得太猛。这个脚本只把 _garmentRamp 的档数插值加倍，
// 内层皮肤 / 头发 / 帽子一律不动，用来隔离「档数」这一个变量。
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

/// 平均梯度幅值：4 邻域内的平均灰度差，和 edge_density.py 的 lcMed 同口径。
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
  test('外层色阶倍率 A/B', () async {
    final path = Platform.environment['RECIPES'] ?? 'build/regen/daily.json';
    final out = Platform.environment['OUT'] ?? 'build/preview_ab_ramp.png';
    final limit = int.tryParse(Platform.environment['PICK'] ?? '6') ?? 6;
    final raw = jsonDecode(File(path).readAsStringSync()) as List;
    final chosen = <SkinRecipe>[];
    for (final item in raw.take(limit)) {
      final ok = (item as Map)['ok'];
      if (ok != null && ok != true) continue;
      chosen.add(SkinRecipe.fromJson(
          (item['recipe'] as Map).cast<String, dynamic>()));
    }

    const cell = 200;
    const patchW = cell * 4;
    // 三列：现状（量化 5 档）/ 面内连续渐变 / 连续 + 档数加倍
    final modes = <(String, int, bool)>[
      ('量化', 1, false),
      ('连续', 1, true),
      ('连续x2', 2, true),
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
      setRampStepMultiplier(m.$2);
      setColumnGradient(m.$3);
      for (var i = 0; i < chosen.length; i++) {
        final png = await paintPixelSkin(chosen[i]);
        final skin = await _rgba(png);
        final patch = renderOrthographic(skin, cell, cell);
        // ignore: avoid_print
        print('${chosen[i].name}  ${m.$1}  '
            'grad=${_gradMean(skin, 64, 64).toStringAsFixed(4)}');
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
    setRampStepMultiplier(1);
    setColumnGradient(false);

    Directory('build').createSync(recursive: true);
    await _writePng(canvas, w, h, out);
    // ignore: avoid_print
    print('已写入 $out  ${w}x$h（1列量化 / 2列连续 / 3列连续x2）');
  }, timeout: const Timeout(Duration(minutes: 10)));
}
