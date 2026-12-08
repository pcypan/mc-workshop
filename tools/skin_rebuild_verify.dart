/// 只统计「有配方来源」的 50 张内置原创皮肤，对比重绘前后的层次指标。
/// 58 张外部抓取皮肤没有配方、本次未改，不参与对比。
/// 跑法：flutter test tools/skin_rebuild_verify.dart
library;

import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';

double _lum(int r, int g, int b) => (0.299 * r + 0.587 * g + 0.114 * b) / 255;

Future<(Uint8List, int, int)> _rgba(Uint8List png) async {
  final codec = await ui.instantiateImageCodec(png);
  final f = await codec.getNextFrame();
  final d = await f.image.toByteData(format: ui.ImageByteFormat.rawRgba);
  return (d!.buffer.asUint8List(), f.image.width, f.image.height);
}

Future<(int, int)> _stats(String path) async {
  final (p, w, h) = await _rgba(File(path).readAsBytesSync());
  final colors = <int>{};
  final buckets = List<int>.filled(10, 0);
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      final i = (y * w + x) * 4;
      if (p[i + 3] < 8) continue;
      colors.add((p[i] << 16) | (p[i + 1] << 8) | p[i + 2]);
      final l = _lum(p[i], p[i + 1], p[i + 2]);
      buckets[(l * 10).floor().clamp(0, 9)]++;
    }
  }
  return (colors.length, buckets.where((v) => v > 0).length);
}

void main() {
  test('有配方的内置皮肤重绘对比', () async {
    final listFile = File('build/recipe_files.txt');
    if (!listFile.existsSync()) {
      print('缺少配方文件清单');
      return;
    }
    final files = listFile
        .readAsLinesSync()
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty)
        .toList();

    var sumOldC = 0, sumNewC = 0, sumOldB = 0, sumNewB = 0;
    var count = 0;
    final samples = <String>[];
    for (final name in files) {
      final oldPath = 'assets/builtin_skins.flat.backup/$name';
      final newPath = 'assets/builtin_skins/$name';
      if (!File(oldPath).existsSync() || !File(newPath).existsSync()) continue;
      final (oc, ob) = await _stats(oldPath);
      final (nc, nb) = await _stats(newPath);
      sumOldC += oc;
      sumNewC += nc;
      sumOldB += ob;
      sumNewB += nb;
      count++;
      if (samples.length < 8) {
        samples.add('  $name: 颜色 $oc -> $nc, 明度桶 $ob -> $nb');
      }
    }
    print('=== 内置原创皮肤重绘对比（$count 张，有配方来源）===');
    for (final s in samples) {
      print(s);
    }
    print('平均颜色数: ${(sumOldC / count).toStringAsFixed(1)} -> '
        '${(sumNewC / count).toStringAsFixed(1)}'
        '  提升 ${((sumNewC / sumOldC - 1) * 100).toStringAsFixed(0)}%');
    print('平均明度桶: ${(sumOldB / count).toStringAsFixed(2)} -> '
        '${(sumNewB / count).toStringAsFixed(2)}');
  });
}
