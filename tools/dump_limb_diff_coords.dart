// 把 full vs short 的差异像素坐标完整打出来，不信任何分区假设。
//
// 前面几轮都用「UV 分区」去归类差异，每次都在怀疑「分区是不是写错了」。
// 这次换个笨办法：直接列出所有差异点的 (x,y)，按行聚合，肉眼就能看出
// 它们是否集中在手臂/腿的矩形里。
//
// 用法：flutter test tools/dump_limb_diff_coords.dart
library;

import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('列出全部差异坐标', () async {
    final a = await _rgba(
        File('D:/MCWorkshop/_limb_short_tshirt_raw.png').readAsBytesSync());
    final b = await _rgba(
        File('D:/MCWorkshop/_limb_long_tshirt_raw.png').readAsBytesSync());

    // 按行聚合：这一行有几个差异像素、x 落在哪些区间。
    for (var y = 0; y < 64; y++) {
      final xs = <int>[];
      for (var x = 0; x < 64; x++) {
        final i = (y * 64 + x) * 4;
        if (a[i] != b[i] || a[i + 1] != b[i + 1] || a[i + 2] != b[i + 2]) {
          xs.add(x);
        }
      }
      if (xs.isEmpty) continue;
      // 压成区间串，太长就截断。
      final ranges = <String>[];
      var s = xs.first, p = xs.first;
      for (var k = 1; k < xs.length; k++) {
        if (xs[k] == p + 1) {
          p = xs[k];
        } else {
          ranges.add(s == p ? '$s' : '$s-$p');
          s = xs[k];
          p = xs[k];
        }
      }
      ranges.add(s == p ? '$s' : '$s-$p');
      // ignore: avoid_print
      print('y=$y  ${xs.length}px  x: ${ranges.join(",")}');
    }
  });
}

Future<Uint8List> _rgba(Uint8List png) async {
  final codec = await ui.instantiateImageCodec(png);
  final frame = await codec.getNextFrame();
  final data =
      await frame.image.toByteData(format: ui.ImageByteFormat.rawRgba);
  frame.image.dispose();
  return data!.buffer.asUint8List();
}
