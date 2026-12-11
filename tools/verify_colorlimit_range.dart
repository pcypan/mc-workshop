// 验证「colorLimit 该不该从 24 放宽」——用真实配方量化五档限色的画质差异。
//
// ## 为什么需要这个
//
// 570 张真实 NameMC 皮肤的色数中位是 57，75% 分位 103。而我们提示词把
// colorLimit 硬锁在 12-24。直觉上「真实玩家用得更多色，所以该放宽」。
//
// 但这个推论有三个漏洞，必须实测才能成立：
//
//   1. **口径不同**。NameMC 纹理是已画好的成品（含手绘渐变/抗锯齿），
//      我们的渲染器是「先生成再吸附到 N 个代表色」，两者色数不可直接比。
//   2. **历史结论是反的**。项目记忆明确记着：不限色 315-365 色 = 磨砂塑料，
//      限色 24 = 32-49 色 = 像素画。放宽可能会往「糊」的方向走。
//   3. **「色数多」不等于「好看」**。真正的画质指标是层次（相邻像素亮度差）
//      和近白占比，不是色数本身。这正是 edgeLight 那次翻车的教训。
//
// ## 判据（三项，全部量化，不看感觉）
//
//   · distinct : 去重色数。太低=干瘪，太高=磨砂塑料。目标是像素画区间。
//   · layers   : 层次 = 相邻像素亮度差 >24 的占比。**这是主判据**，
//                它衡量画面有没有「块面感」，色数只是手段。
//   · nearWhite: 近白像素占比。过高说明高光糊成一片。
//
// 五档 16 / 24 / 32 / 40 / 48 各渲染同一批配方，比较三项指标的均值。
//
// ## 一个必须避开的口径坑（项目记忆里踩过）
//
// 「相邻像素差的中位数」恒为 0（64×64 里过半相邻对属色块内部）。
// 必须用「差值>24 的占比」，不能用中位数或均值。
//
// 用法：flutter test tools/verify_colorlimit_range.dart
library;

import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/skin_recipe.dart';
import 'package:mc_localizer_flutter/launcher/pixel_skin_painter.dart';

const int _sampleCount = 24;

void main() {
  final all =
      jsonDecode(File('tools/builtin_recipes.json').readAsStringSync()) as List;

  // 等距抽样，覆盖配色跨度而不是只取头部几个
  final step = math.max(1, all.length ~/ _sampleCount);
  final sample = <Map<String, dynamic>>[];
  for (var i = 0; i < all.length && sample.length < _sampleCount; i += step) {
    final e = all[i];
    if (e is Map<String, dynamic> && e['recipe'] is Map) {
      sample.add(Map<String, dynamic>.from(e['recipe'] as Map));
    } else if (e is Map<String, dynamic>) {
      sample.add(e);
    }
  }

  test('五档限色画质对比', () async {
    // ignore: avoid_print
    print('样本 ${sample.length} 份配方\n');
    // ignore: avoid_print
    print('${'limit'.padLeft(6)} ${'色数'.padLeft(8)} '
        '${'层次%'.padLeft(8)} ${'近白%'.padLeft(8)} ${'面均色'.padLeft(8)}');

    for (final limit in [0, 8, 12, 16, 20, 24, 32, 48]) {
      var sumColors = 0.0, sumLayers = 0.0, sumWhite = 0.0, sumFaceCol = 0.0;
      var ok = 0;
      for (final raw in sample) {
        final j = Map<String, dynamic>.from(raw);
        j['colorLimit'] = limit;
        try {
          final png = await paintPixelSkin(SkinRecipe.fromJson(j));
          final px = await _rgba(png);
          final m = _metrics(px);
          sumColors += m.colors;
          sumLayers += m.layers;
          sumWhite += m.nearWhite;
          sumFaceCol += m.faceColors;
          ok++;
        } catch (_) {
          // 单份配方失败不影响整体，但要记录成功率
        }
      }
      if (ok == 0) continue;
      // ignore: avoid_print
      print('${limit.toString().padLeft(6)} '
          '${(sumColors / ok).toStringAsFixed(1).padLeft(8)} '
          '${(sumLayers / ok * 100).toStringAsFixed(2).padLeft(8)} '
          '${(sumWhite / ok * 100).toStringAsFixed(2).padLeft(8)} '
          '${(sumFaceCol / ok).toStringAsFixed(1).padLeft(8)}   '
          '($ok/${sample.length} 成功)');
    }
  }, timeout: const Timeout(Duration(minutes: 10)));
}

/// 三项画质指标。
({double colors, double layers, double nearWhite, double faceColors})
    _metrics(Uint8List px) {
  final seen = <int>{};
  var layers = 0, pairs = 0, nearWhite = 0, opaque = 0;

  bool isOpaque(int x, int y) => px[(y * 64 + x) * 4 + 3] >= 8;
  double lum(int x, int y) {
    final o = (y * 64 + x) * 4;
    return 0.2126 * px[o] + 0.7152 * px[o + 1] + 0.0722 * px[o + 2];
  }

  for (var y = 0; y < 64; y++) {
    for (var x = 0; x < 64; x++) {
      if (!isOpaque(x, y)) continue;
      opaque++;
      final o = (y * 64 + x) * 4;
      seen.add(px[o] << 16 | px[o + 1] << 8 | px[o + 2]);
      if (lum(x, y) > 230) nearWhite++;
      // 只统计右邻和下邻，避免重复计数
      if (x < 63 && isOpaque(x + 1, y)) {
        pairs++;
        if ((lum(x, y) - lum(x + 1, y)).abs() > 24) layers++;
      }
      if (y < 63 && isOpaque(x, y + 1)) {
        pairs++;
        if ((lum(x, y) - lum(x, y + 1)).abs() > 24) layers++;
      }
    }
  }
  // 躯干正面 8×12 的色数——单看这一块，排除整图大量小部件干扰
  final faceSeen = <int>{};
  for (var y = 20; y < 32; y++) {
    for (var x = 20; x < 28; x++) {
      if (!isOpaque(x, y)) continue;
      final o = (y * 64 + x) * 4;
      faceSeen.add(px[o] << 16 | px[o + 1] << 8 | px[o + 2]);
    }
  }
  return (
    colors: seen.length.toDouble(),
    layers: pairs == 0 ? 0 : layers / pairs,
    nearWhite: opaque == 0 ? 0 : nearWhite / opaque,
    faceColors: faceSeen.length.toDouble(),
  );
}

Future<Uint8List> _rgba(Uint8List png) async {
  final codec = await ui.instantiateImageCodec(png);
  final frame = await codec.getNextFrame();
  final data = await frame.image.toByteData(format: ui.ImageByteFormat.rawRgba);
  frame.image.dispose();
  return data!.buffer.asUint8List();
}
