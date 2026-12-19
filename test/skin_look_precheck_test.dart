import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/vision_chat.dart';
import 'package:mc_localizer_flutter/launcher/skin_look_review.dart';
import 'package:mc_localizer_flutter/launcher/skin_turnaround.dart';

Uint8List _flat(int n, List<int> rgb) {
  final b = Uint8List(n * 4);
  for (var i = 0; i < b.length; i += 4) {
    b[i] = rgb[0];
    b[i + 1] = rgb[1];
    b[i + 2] = rgb[2];
    b[i + 3] = 255;
  }
  return b;
}

void main() {
  test('纯色四视图算糊图', () {
    final s = skinSheetColorStats(_flat(672 * 408, [128, 128, 128]));
    expect(s.distinct, 1);
    expect(s.topShare, 1.0);
    expect(s.looksBlank, isTrue);
  });

  test('两种颜色也算糊图', () {
    final b = _flat(672 * 408, [128, 128, 128]);
    for (var i = 0; i < b.length / 2; i += 4) {
      b[i] = 10;
    }
    final s = skinSheetColorStats(b);
    expect(s.distinct, 2);
    expect(s.looksBlank, isTrue);
  });

  test('正常配色不算糊图', () {
    final b = _flat(672 * 408, [128, 128, 128]);
    const palette = [
      [200, 30, 30],
      [30, 60, 200],
      [240, 220, 180],
      [40, 40, 40],
      [250, 250, 250],
      [90, 140, 60],
      [160, 90, 200],
    ];
    var p = 0;
    for (var i = 0; i < b.length; i += 4) {
      final c = palette[p++ % palette.length];
      b[i] = c[0];
      b[i + 1] = c[1];
      b[i + 2] = c[2];
    }
    final s = skinSheetColorStats(b);
    expect(s.distinct, 7);
    expect(s.looksBlank, isFalse);
  });

  test('糊图在问模型之前就被拦下（不花视觉调用）', () async {
    final sheet = SkinTurnaround(_flat(672 * 408, [128, 128, 128]), 672, 408);
    final out = await reviewSkinLook(
      const VisionChatConfig(
        baseUrl: 'https://example.invalid/v1',
        apiKey: 'sk-x',
        model: 'some-vision-model',
      ),
      sheet,
    );
    expect(out.skipped, isFalse);
    final r = out.report!;
    expect(r.pass, isFalse);
    expect(r.issues.single.kind, 'lookBlankSheet');
    expect(r.metrics['source'], 'precheck');
    expect(r.toRepairPrompt(), isNotEmpty);
  });
}
