// 诊断用：统计每张皮肤里「接近纯黑」的像素分布，定位到底是哪块被描黑了。
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('黑色像素分布', () async {
    for (final name in ['sunfire-voyager.png', 'catmouse-chase.png']) {
      final codec = await ui.instantiateImageCodec(
          File('assets/builtin_skins/$name').readAsBytesSync());
      final img = (await codec.getNextFrame()).image;
      final bd = await img.toByteData(format: ui.ImageByteFormat.rawRgba);
      final d = bd!.buffer.asUint8List();
      final w = img.width;
      var dark = 0, opaque = 0;
      final rows = <int, int>{};
      for (var y = 0; y < img.height; y++) {
        for (var x = 0; x < w; x++) {
          final i = (y * w + x) * 4;
          if (d[i + 3] < 200) continue;
          opaque++;
          final l = (0.299 * d[i] + 0.587 * d[i + 1] + 0.114 * d[i + 2]) / 255;
          if (l < 0.12) {
            dark++;
            rows[y] = (rows[y] ?? 0) + 1;
          }
        }
      }
      // ignore: avoid_print
      print('$name: 不透明 $opaque，近黑 $dark '
          '(${(dark / opaque * 100).toStringAsFixed(1)}%)');
      final sorted = rows.entries.toList()..sort((a, b) => a.key - b.key);
      // ignore: avoid_print
      print('  近黑按行: ${sorted.map((e) => "y${e.key}:${e.value}").join(" ")}');
    }
  }, timeout: const Timeout(Duration(minutes: 2)));
}
