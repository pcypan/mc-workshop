// Dart 直绘执行器 ↔ Python 引擎逐字节对拍。
//
// 跑法：
//   1) python tools\dump_ir.py        # 导出 IR + Python 画的 RGBA
//   2) flutter test --no-pub tools\direct_skin_engine_test.dart
//
// 比的是 RGBA 不是 PNG：两边 PNG 编码器不同，字节必然不同；像素必须相同。
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/direct_skin_engine.dart';

void main() {
  test('Dart 直绘执行器与 Python 引擎逐字节一致', () {
    final dir = Directory('build/ir');
    expect(dir.existsSync(), isTrue,
        reason: r'先跑 python tools\dump_ir.py 导出 IR');

    final jsons = dir
        .listSync()
        .whereType<File>()
        .where((f) => f.path.endsWith('.json'))
        .toList()
      ..sort((a, b) => a.path.compareTo(b.path));
    expect(jsons, isNotEmpty, reason: 'build/ir 里没有 IR');

    final failures = <String>[];
    for (final j in jsons) {
      final name = j.uri.pathSegments.last;
      final spec = jsonDecode(j.readAsStringSync()) as Map<String, dynamic>;
      final paint = DirectSkinEngine.render(spec);

      final refPath = '${j.path.substring(0, j.path.length - 5)}.rgba';
      final refFile = File(refPath);
      if (!refFile.existsSync()) {
        failures.add('$name 缺参考像素');
        continue;
      }
      final ref = refFile.readAsBytesSync();
      if (paint.rgba.length != ref.length) {
        failures.add('$name 尺寸不符：dart ${paint.rgba.length} vs py ${ref.length}');
        continue;
      }

      var bad = 0;
      String? first;
      for (var p = 0; p * 4 < ref.length; p++) {
        for (var k = 0; k < 4; k++) {
          final i = p * 4 + k;
          if (paint.rgba[i] != ref[i]) {
            bad++;
            first ??= '首错 px(${p % paint.width},${p ~/ paint.width}) '
                '通道$k dart=${paint.rgba[i]} py=${ref[i]}';
          }
        }
      }
      if (bad != 0) {
        failures.add('$name：$bad 字节不同，$first');
      } else {
        // ignore: avoid_print
        print('OK $name  ${paint.width}x${paint.height}  '
            '覆盖 ${paint.coverage.toStringAsFixed(3)}');
      }
    }
    expect(failures, isEmpty, reason: failures.join('\n'));
  });
}
