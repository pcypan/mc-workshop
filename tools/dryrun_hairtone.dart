// 离线把配方 json 里的 hairHex 过一遍「抬底 -> 上移 -> 中段减压」三段，
// 输出到 OUT 指定的 json，并打印改前/改后分布。不调 API、不渲染。
// 用法：SRC=build/regen/fs30_r1.json OUT=build/regen/fs30_r1_mid.json \
//        flutter test tools/dryrun_hairtone.dart
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/recipe_generator.dart';

double lum(String hex) {
  final v = int.parse(hex.substring(1), radix: 16);
  return (0.299 * ((v >> 16) & 0xFF) +
          0.587 * ((v >> 8) & 0xFF) +
          0.114 * (v & 0xFF)) /
      255.0;
}

void main() {
  test('预演发色分布', () {
    final src = Platform.environment['SRC'] ?? 'build/regen/fs30_r1.json';
    final out = Platform.environment['OUT'];
    final raw = jsonDecode(File(src).readAsStringSync()) as List;
    final before = <double>[];
    final after = <double>[];
    var changed = 0;
    for (final e in raw) {
      final m = e as Map;
      if (m['ok'] != true) continue;
      final recipe = m['recipe'] as Map;
      final head = recipe['head'] as Map;
      if (head['hairStyle'] == 'none') continue;
      final name = recipe['name'] as String;
      final hex0 = head['hairHex'] as String? ?? '#000000';
      final hex1 = dilateHairMidBudget(
          dilateHairToneBudget(liftHairTone(hex0, name), name), name);
      if (hex1 != hex0) changed++;
      head['hairHex'] = hex1;
      before.add(lum(hex0));
      after.add(lum(hex1));
    }
    if (out != null && out.isNotEmpty) {
      File(out).writeAsStringSync(const JsonEncoder.withIndent('  ').convert(raw));
    }
    String hist(List<double> v) {
      v.sort();
      final n = v.length;
      final bins = [
        [0.0, 0.10, '纯黑'],
        [0.10, 0.22, '深'],
        [0.22, 0.38, '中'],
        [0.38, 0.55, '浅'],
        [0.55, 1.01, '亮'],
      ];
      final parts = bins.map((b) {
        final c =
            v.where((x) => x >= (b[0] as double) && x < (b[1] as double)).length;
        return '${b[2]} ${(100 * c / n).round()}%';
      }).join('  ');
      return '中位 ${v[n ~/ 2].toStringAsFixed(3)}  $parts';
    }
    // ignore: avoid_print
    print('n=${before.length}  改动 $changed 条');
    // ignore: avoid_print
    print('改前  ${hist(before)}');
    // ignore: avoid_print
    print('改后  ${hist(after)}');
    // ignore: avoid_print
    print('真人  中位 0.328  纯黑 16%  深 16%  中 25%  浅 18%  亮 24%');
  });
}
