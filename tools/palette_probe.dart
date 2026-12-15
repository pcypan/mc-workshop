// 取色探针：把若干张真实参考图丢进 paletteFromPng，看它到底采出什么。
// 用途：验证「参考图 → 主色」在非白底立绘（照片/截图/半身像）上是否还可用。
//
// 跑法：
//   $env:IMGS='a.jpg,b.png'; $env:OUT='build/palette_probe.txt'
//   flutter test tools\palette_probe.dart
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/skin_image_channel.dart';

void main() {
  test('palette probe', () async {
    final raw = Platform.environment['IMGS'] ?? '';
    final outPath = Platform.environment['OUT'] ?? 'build/palette_probe.txt';
    final files = raw.split(',').where((s) => s.trim().isNotEmpty).toList();
    final buf = StringBuffer();
    for (final f in files) {
      final path = f.trim();
      final bytes = File(path).readAsBytesSync();
      final sw = Stopwatch()..start();
      final p = await paletteFromPng(bytes);
      sw.stop();
      buf.writeln('=== $path  (${(bytes.length / 1024).round()}KB, ${sw.elapsedMilliseconds}ms)');
      if (p == null) {
        buf.writeln('    NULL —— 一个有效色块都没采到');
      } else {
        buf.writeln('    ${p.width}x${p.height}  ${p.swatches.length} 色: ${p.swatches.join(' ')}');
        buf.writeln('    clause: ${p.toPromptClause()}');
      }
      buf.writeln();
    }
    File(outPath).parent.createSync(recursive: true);
    File(outPath).writeAsStringSync(buf.toString());
    // ignore: avoid_print
    print(buf.toString());
  });
}
