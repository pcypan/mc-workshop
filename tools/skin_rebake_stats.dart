// 重烘前后的全量统计：色数 + 「平涂区颗粒能量」。
//
// 颗粒能量：只统计 3×3 邻域里不透明色数 ≤2 的平涂像素，量它与邻域中位色的
// 平均通道差。脏斑（随机色块）会把这块数值顶高；刻意的同色相颗粒也会，
// 但它同时不增加色数 —— 所以两个指标要一起看。
//
// 用法：flutter test tools/skin_rebake_stats.dart
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('重烘前后全量统计', () async {
    final before = Directory('build/skin_before_v11020');
    final after = Directory('assets/builtin_skins');

    var nb = 0, na = 0;
    var cb = 0.0, ca = 0.0;
    var hb = 0.0, ha = 0.0;

    for (final f in after.listSync().whereType<File>()) {
      if (!f.path.endsWith('.png')) continue;
      final name = f.uri.pathSegments.last;
      final old = File('${before.path}/$name');
      if (!old.existsSync()) continue;
      final s1 = await _stats(old.readAsBytesSync());
      final s2 = await _stats(f.readAsBytesSync());
      nb++;
      na++;
      cb += s1.$1;
      ca += s2.$1;
      hb += s1.$2;
      ha += s2.$2;
    }
    // ignore: avoid_print
    print('样本 ${nb} 张');
    // ignore: avoid_print
    print('平均色数：前 ${(cb / nb).toStringAsFixed(1)} → 后 ${(ca / na).toStringAsFixed(1)}');
    // ignore: avoid_print
    print('平涂区颗粒能量：前 ${(hb / nb).toStringAsFixed(2)} → 后 ${(ha / na).toStringAsFixed(2)}');
  }, timeout: const Timeout(Duration(minutes: 20)));
}

Future<(int, double)> _stats(Uint8List png) async {
  final codec = await ui.instantiateImageCodec(png);
  final im = (await codec.getNextFrame()).image;
  final w = im.width, h = im.height;
  final d = (await im.toByteData(format: ui.ImageByteFormat.rawRgba))!
      .buffer
      .asUint8List();
  im.dispose();

  int key(int x, int y) =>
      (d[(y * w + x) * 4] << 16) |
      (d[(y * w + x) * 4 + 1] << 8) |
      d[(y * w + x) * 4 + 2];
  int alpha(int x, int y) => d[(y * w + x) * 4 + 3];

  final colors = <int>{};
  var hf = 0.0, n = 0;
  for (var y = 1; y < h - 1; y++) {
    for (var x = 1; x < w - 1; x++) {
      if (alpha(x, y) < 200) continue;
      colors.add(key(x, y));
      // 邻域色数
      final set = <int>{};
      for (var dy = -1; dy <= 1; dy++) {
        for (var dx = -1; dx <= 1; dx++) {
          if (alpha(x + dx, y + dy) < 200) continue;
          set.add(key(x + dx, y + dy));
        }
      }
      if (set.length > 2) continue; // 只在平涂区量
      // 邻域中位色（按每通道排序取中）
      final rs = <int>[], gs = <int>[], bs = <int>[];
      for (var dy = -1; dy <= 1; dy++) {
        for (var dx = -1; dx <= 1; dx++) {
          if (dx == 0 && dy == 0) continue;
          if (alpha(x + dx, y + dy) < 200) continue;
          final i = ((y + dy) * w + (x + dx)) * 4;
          rs.add(d[i]);
          gs.add(d[i + 1]);
          bs.add(d[i + 2]);
        }
      }
      if (rs.length < 4) continue;
      rs.sort();
      gs.sort();
      bs.sort();
      final mr = rs[rs.length ~/ 2], mg = gs[gs.length ~/ 2], mb = bs[bs.length ~/ 2];
      final i = (y * w + x) * 4;
      hf += ((d[i] - mr).abs() + (d[i + 1] - mg).abs() + (d[i + 2] - mb).abs()) / 3;
      n++;
    }
  }
  return (colors.length, n == 0 ? 0.0 : hf / n);
}
