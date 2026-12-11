// hemCut 四值在像素层面到底改变了什么 —— 决定该收敛还是该保留。
//
// ## 背景与判据
//
// 570 张真实 NameMC 皮肤的分析结果：
//   · 下摆**透明行 = 0** 的占 100%（566/570 完全无透明，另 4 张只有零星）
//   · 但下摆「底边明度分组 ≥2」占 69.6%，≥3 占 29.8%
//
// 即：真实皮肤**从不靠 alpha 挖洞**切下摆，破布感靠**颜色分组**表达。
//
// 我们的渲染器 `_applyHemCut` 三个非 none 值全都走 `_clearRect`（挖透明）。
// 所以问题不是「谁对谁错」，而是：**alpha 挖洞在这个渲染器里是否表达了
// 同样的信息**？如果挖出来的洞在 3D 正交投影下读起来是"衣服破了"而不是
// "画面缺了一块"，那它就是有效表达，不该因为真实皮肤不用就砍掉。
//
// ## 量什么
//
// 对同一批配方，把 hemCut 依次设成 none / ragged / split / asym，测：
//   · holes   : 下摆 2 行内的透明像素数。确认各值真的挖了洞（否则是空转）。
//   · layers  : 相邻像素亮度差 >24 占比（主判据，同 edgeLight 那次口径）。
//   · colors  : 去重色数。
//   · botGroups: 下摆最底非透明行的明度分组数 —— 这是在量真实皮肤用的那个
//                指标，看我们的 alpha 方案是否也顺带产生了颜色分组。
//
// ## 用法：flutter test tools/verify_hemcut_effect.dart

library;

import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/skin_recipe.dart';
import 'package:mc_localizer_flutter/launcher/pixel_skin_painter.dart';

const int _sampleCount = 30;

Future<Uint8List> _rgba(ui.Image img) async {
  final bd = await img.toByteData(format: ui.ImageByteFormat.rawRgba);
  return bd!.buffer.asUint8List();
}

double _lum(int r, int g, int b) => (0.2126 * r + 0.7152 * g + 0.0722 * b) / 255;

class _M {
  int holes = 0;
  double layers = 0;
  int colors = 0;
  int botGroups = 0;
}

/// 躯干外层正面 = (20,20,8,12)；下摆看最下 2 行。
_M _metrics(Uint8List px, int w) {
  final m = _M();
  final seen = <int>{};
  var dj = 0, dt = 0;

  // 全图层次与色数
  for (var y = 0; y < 64; y++) {
    for (var x = 0; x < w; x++) {
      final o = (y * w + x) * 4;
      if (px[o + 3] < 8) continue;
      seen.add((px[o] << 16) | (px[o + 1] << 8) | px[o + 2]);
      if (x + 1 < w) {
        final o2 = o + 4;
        if (px[o2 + 3] >= 8) {
          dt++;
          final d = (_lum(px[o], px[o + 1], px[o + 2]) -
                  _lum(px[o2], px[o2 + 1], px[o2 + 2]))
              .abs();
          if (d * 255 > 24) dj++;
        }
      }
    }
  }
  m.colors = seen.length;
  m.layers = dt == 0 ? 0 : dj / dt;

  // 躯干**外层叠加层**正面，坐标必须按 kOuterBlocks + _OuterFaces 推导。
  //
  // ⚠️ 这里连续踩了两次坐标坑，都是靠最小复现才发现的：
  //   第一次写 (20,20,8,12) —— 那是内层体块正面，量出来洞恒为 0；
  //   第二次写 (28,24,8,12) —— 我以为是 jacket 块，其实 kOuterBlocks 的
  //                            'body' 是 [16,32,8,4,12]，不是 [20,16,...]。
  //                            (28,24) 落在头部区域，洞当然恒为 0。
  //
  // 正确推导：kOuterBlocks['body'] = [x=16, y=32, w=8, d=4, h=12]
  //   sideY  = y + d = 36
  //   frontX = x + d = 20
  //   backX  = x + 2d + w = 28
  // 所以外层躯干正面 = (20,36,8,12)，背面 = (28,36,8,12)。
  //
  // 教训：**别猜 UV 坐标，去读 kOuterBlocks**。猜错两次的代价是误判
  // 「hemCut 完全不生效」，差点去改一个根本没 bug 的渲染路径。
  const bx = 20, bw = 8, by = 36, bh = 12;
  for (var row = bh - 2; row < bh; row++) {
    for (var x = bx; x < bx + bw; x++) {
      if (px[(by + row) * w * 4 + x * 4 + 3] < 8) m.holes++;
    }
  }
  // 从最底往上找第一行有像素的
  for (var row = bh - 1; row >= 0; row--) {
    final lums = <double>[];
    for (var x = bx; x < bx + bw; x++) {
      final o = (by + row) * w * 4 + x * 4;
      if (px[o + 3] < 8) continue;
      lums.add(_lum(px[o], px[o + 1], px[o + 2]));
    }
    if (lums.isEmpty) continue;
    lums.sort();
    var n = 1;
    var last = lums.first;
    for (final v in lums.skip(1)) {
      if (v - last > 8 / 255) {
        n++;
        last = v;
      }
    }
    m.botGroups = n;
    break;
  }
  return m;
}

void main() {
  final all =
      jsonDecode(File('tools/builtin_recipes.json').readAsStringSync()) as List;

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

  test('hemCut 四值像素效果对比', () async {
    // ignore: avoid_print
    print('样本 ${sample.length} 份配方（强制 garmentStyle=panel 铺满）\n');
    // ignore: avoid_print
    print('${'hemCut'.padLeft(9)} ${'洞像素'.padLeft(8)} '
        '${'层次%'.padLeft(8)} ${'色数'.padLeft(7)} ${'底边分组'.padLeft(9)}');

    for (final cut in ['none', 'ragged', 'split', 'asym']) {
      var sumHoles = 0.0, sumLayers = 0.0, sumColors = 0.0, sumBot = 0.0;
      var ok = 0;
      for (final raw in sample) {
        final j = Map<String, dynamic>.from(raw);
        final ou = Map<String, dynamic>.from((j['outer'] as Map?) ?? {});
        ou['hemCut'] = cut;
        // —— 必须先把外套铺满，否则测不出 hemCut ——
        //
        // 第一次跑时四个值洞像素完全相同（都是 11.7），连 none 也有洞。
        // 根因：builtin 42 份里 outline 12 份 + open 8 份，这两种本来就
        // 在外层留空，且 _applyHemCut 对非 panel 风格根本不生效。
        // 「洞」是 garmentStyle 造成的，不是 hemCut。要隔离 hemCut 就必须
        // 先把 garmentStyle 钉在 panel，让外套本身铺满。
        ou['garmentStyle'] = 'panel';
        j['outer'] = ou;
        try {
          final png = await paintPixelSkin(SkinRecipe.fromJson(j));
          final codec = await ui.instantiateImageCodec(png);
          final frame = await codec.getNextFrame();
          final px = await _rgba(frame.image);
          final m = _metrics(px, frame.image.width);
          sumHoles += m.holes;
          sumLayers += m.layers;
          sumColors += m.colors;
          sumBot += m.botGroups;
          ok++;
        } catch (_) {
          // 单份失败不影响整体
        }
      }
      if (ok == 0) continue;
      // ignore: avoid_print
      print('${cut.padLeft(9)} '
          '${(sumHoles / ok).toStringAsFixed(1).padLeft(8)} '
          '${(sumLayers / ok * 100).toStringAsFixed(2).padLeft(8)} '
          '${(sumColors / ok).toStringAsFixed(1).padLeft(7)} '
          '${(sumBot / ok).toStringAsFixed(2).padLeft(9)}   ($ok/${sample.length})');
    }
  }, timeout: const Timeout(Duration(minutes: 10)));
}
