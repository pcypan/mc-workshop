// 皮肤图像质量体检：逐张统计颜色数、明度分桶覆盖、不透明覆盖率、
// 相邻像素明度跳变率，并标出可疑图（画崩/过暗/过空）。
//
// 用法：
//   flutter test tools/skin_quality_audit.dart
//
// 输出一份按可疑度排序的报告到 build/skin_quality_report.txt。
// 判定依据：
//   * 颜色数 < 20        —— 色阶没生效或大面积纯色
//   * 明度桶 < 4         —— 层次不足，整张压缩在一个明度区间
//   * 不透明覆盖率 < 8%  —— 主体缺失（UV 坐标画错位置）
//   * 不透明覆盖率 > 70% —— 外层把整张 UV 都铺满了，内层细节必然全被遮住
//     （标准人形皮肤 UV 占位本身就有 46.9%，带外层配件到 60% 属正常，
//      阈值必须踩在「明显异常」而不是「正常偏满」上）
//   * 平均明度 < 0.12    —— 过暗，游戏里看不出细节
//   * 平均明度 > 0.92    —— 过亮，白成一片
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';

class _Stats {
  _Stats(this.name, this.colors, this.buckets, this.coverage, this.edge,
      this.meanLum, this.flags);
  final String name;
  final int colors;
  final int buckets;
  final double coverage;
  final double edge;
  final double meanLum;
  final List<String> flags;

  @override
  String toString() =>
      '${name.padRight(34)} 色$colors'.padRight(44) +
      ' 桶$buckets'.padRight(8) +
      ' 覆盖${(coverage * 100).toStringAsFixed(0)}%'.padRight(12) +
      ' 跳变${(edge * 100).toStringAsFixed(0)}%'.padRight(12) +
      ' 均明${meanLum.toStringAsFixed(2)}'.padRight(10) +
      (flags.isEmpty ? '' : ' ⚠ ${flags.join(" / ")}');
}

Future<_Stats> _audit(String path) async {
  final name = path.split(RegExp(r'[/\\]')).last;
  final bytes = File(path).readAsBytesSync();
  final codec = await ui.instantiateImageCodec(bytes);
  final frame = await codec.getNextFrame();
  final img = frame.image;
  final data = await img.toByteData(format: ui.ImageByteFormat.rawRgba);
  final px = data!.buffer.asUint8List();
  final w = img.width, h = img.height;

  final colors = <int>{};
  final buckets = List<int>.filled(10, 0);
  final lum = Float64List(w * h);
  var opaque = 0;
  var lumSum = 0.0;

  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      final i = (y * w + x) * 4;
      final a = px[i + 3];
      final r = px[i], g = px[i + 1], b = px[i + 2];
      if (a < 200) continue;
      opaque++;
      colors.add((a << 24) | (r << 16) | (g << 8) | b);
      final l = (0.2126 * r + 0.7152 * g + 0.0722 * b) / 255.0;
      lum[y * w + x] = l;
      lumSum += l;
      final bi = (l * 10).floor().clamp(0, 9);
      buckets[bi]++;
    }
  }

  // 水平相邻明度跳变：只统计两个都不透明的像素对。
  var pairs = 0, jumps = 0;
  for (var y = 0; y < h; y++) {
    for (var x = 0; x + 1 < w; x++) {
      final a0 = px[(y * w + x) * 4 + 3];
      final a1 = px[(y * w + x + 1) * 4 + 3];
      if (a0 < 200 || a1 < 200) continue;
      pairs++;
      if ((lum[y * w + x] - lum[y * w + x + 1]).abs() > 0.05) jumps++;
    }
  }

  final covered = buckets.where((c) => c >= (opaque * 0.005)).length;
  final coverage = opaque / (w * h);
  final meanLum = opaque == 0 ? 0.0 : lumSum / opaque;
  final edge = pairs == 0 ? 0.0 : jumps / pairs;

  // 披风是 10×16 的小面，能容纳的独立颜色天然比皮肤少一个量级，
  // 用皮肤的标准（20 色）去判它必然误报。披风的健康下限是「色阶生效」，
  // 即至少 12 色——2–3 色说明还在纯色平涂。
  final isCape = name.endsWith('_cape.png');
  final minColors = isCape ? 12 : 20;

  final flags = <String>[];
  if (colors.length < minColors) flags.add('颜色过少');
  if (covered < 4) flags.add('层次不足');
  if (coverage < 0.08) flags.add('主体缺失');
  if (coverage > 0.70) flags.add('外层盖满');
  if (meanLum < 0.12) flags.add('过暗');
  if (meanLum > 0.92) flags.add('过亮');

  return _Stats(name, colors.length, covered, coverage, edge, meanLum, flags);
}

void main() {
  test('皮肤图像质量体检', () async {
    final dir = Directory('assets/builtin_skins');
    final files = dir
        .listSync()
        .whereType<File>()
        .where((f) => f.path.endsWith('.png'))
        .toList()
      ..sort((a, b) => a.path.compareTo(b.path));

    final all = <_Stats>[];
    for (final f in files) {
      all.add(await _audit(f.path));
    }

    final skins = all.where((s) => !s.name.endsWith('_cape.png')).toList();
    final flagged = skins.where((s) => s.flags.isNotEmpty).toList();

    final buf = StringBuffer();
    buf.writeln('皮肤图像质量体检报告');
    buf.writeln('=' * 100);
    buf.writeln('皮肤本体 ${skins.length} 张，披风 ${all.length - skins.length} 张');
    if (skins.isNotEmpty) {
      final avgColors =
          skins.map((s) => s.colors).reduce((a, b) => a + b) / skins.length;
      final avgBuckets =
          skins.map((s) => s.buckets).reduce((a, b) => a + b) / skins.length;
      final avgEdge =
          skins.map((s) => s.edge).reduce((a, b) => a + b) / skins.length;
      buf.writeln('平均颜色数 ${avgColors.toStringAsFixed(1)}'
          ' · 平均明度桶 ${avgBuckets.toStringAsFixed(2)}'
          ' · 平均跳变率 ${(avgEdge * 100).toStringAsFixed(1)}%');
    }
    buf.writeln();
    buf.writeln('⚠ 可疑 ${flagged.length} 张');
    for (final s in flagged) {
      buf.writeln('  $s');
    }
    buf.writeln();
    buf.writeln('全部明细');
    buf.writeln('-' * 100);
    for (final s in all) {
      buf.writeln(s);
    }

    File('build/skin_quality_report.txt')
      ..createSync(recursive: true)
      ..writeAsStringSync(buf.toString());

    // ignore: avoid_print
    print(buf.toString());

    // 疑似画崩的（主体缺失 / 过暗 / 过亮）必须为零，否则说明配方有问题。
    final broken = flagged
        .where((s) =>
            s.flags.contains('主体缺失') ||
            s.flags.contains('过暗') ||
            s.flags.contains('过亮'))
        .toList();
    expect(broken, isEmpty, reason: '有皮肤画崩: $broken');
  }, timeout: const Timeout(Duration(minutes: 10)));
}
