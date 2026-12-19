/// 本地美学分：只钉「排序能分得开」，不钉具体小数。
library;

import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/skin_aesthetics.dart';
import 'package:mc_localizer_flutter/core/skin_recipe.dart';
import 'package:mc_localizer_flutter/launcher/pixel_skin_painter.dart';
import 'package:mc_localizer_flutter/launcher/skin_turnaround.dart';

/// 生成一张纯色 64×64（alpha 全开）。
Uint8List _flat(int r, int g, int b) {
  final out = Uint8List(64 * 64 * 4);
  for (var i = 0; i < 64 * 64; i++) {
    out[i * 4] = r;
    out[i * 4 + 1] = g;
    out[i * 4 + 2] = b;
    out[i * 4 + 3] = 255;
  }
  return out;
}

/// 一张确定性噪声图（每格随机深浅）。
Uint8List _noise() {
  final out = Uint8List(64 * 64 * 4);
  var seed = 12345;
  for (var i = 0; i < 64 * 64; i++) {
    seed = (seed * 1103515245 + 12345) & 0x7fffffff;
    final v = seed % 256;
    out[i * 4] = v;
    out[i * 4 + 1] = v;
    out[i * 4 + 2] = v;
    out[i * 4 + 3] = 255;
  }
  return out;
}

const Map<String, String> _palette = {
  'skin': '#E8BD93',
  'skinShade': '#C79A72',
  'base': '#2E6B4F',
  'dark': '#1F4A36',
  'light': '#3F8663',
  'accent': '#D9A441',
  'accent2': '#8C3B2E',
  'eye': '#1A2A22',
  'glow': '#F2E2B8',
  'trim': '#14211B',
  'hair': '#4A3325',
};

Future<Uint8List> _realSkin() async {
  final recipe = SkinRecipe.fromJson({
    'name': '绿林游侠',
    'shading': 'ramp',
    'palette': _palette,
    'head': {
      'base': 'skin',
      'hairStyle': 'slick',
      'hairHex': 'hair',
      'brow': 'hair',
      'mouth': 'trim',
      'mouthStyle': 'line',
      'eye': 'eye',
      'eyeStyle': 'lidded',
      'jaw': 'skinShade',
    },
    'body': {'base': 'base', 'chest': 'light', 'lower': 'dark'},
    'arms': {'base': 'base', 'side': 'dark'},
    'legs': {'base': 'dark', 'boot': 'trim'},
    'outer': {'hat': 'none', 'jacket': 'base'},
  });
  final img = await decodePngToRgba(await paintPixelSkin(recipe));
  return img.rgba;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('纯色图四项几乎全 0，总分低', () {
    final s = scoreSkinAesthetics(_flat(46, 107, 79));
    expect(s.hueSpread, 0);
    expect(s.lightnessSpan, 0);
    expect(s.edgeDensity, 0);
    expect(s.total, lessThan(0.3));
  });

  test('真皮肤明显高于纯色，且高于纯噪声', () async {
    final real = scoreSkinAesthetics(await _realSkin());
    final flat = scoreSkinAesthetics(_flat(46, 107, 79));
    final noise = scoreSkinAesthetics(_noise());
    expect(real.total, greaterThan(flat.total));
    expect(real.total, greaterThan(noise.total),
        reason: '满屏噪点的边缘分要被「过高」惩罚');
    expect(real.hueSpread, greaterThan(0.3));
    expect(real.lightnessSpan, greaterThan(0.4));
  });

  test('bestAestheticIndex 会跳过纯色图', () async {
    final real = await _realSkin();
    final list = [_flat(46, 107, 79), real, _flat(20, 20, 20)];
    expect(bestAestheticIndex(list), 1);
  });

  test('把正脸一只眼睛涂掉后对称分明显下降', () async {
    final real = await _realSkin();
    final broken = Uint8List.fromList(real);
    // 正脸 UV 是 x8..15 / y8..15；把左上角一块直接抹成肤色。
    for (var y = 10; y < 13; y++) {
      for (var x = 8; x < 11; x++) {
        final o = (y * 64 + x) * 4;
        broken[o] = 0xE8;
        broken[o + 1] = 0xBD;
        broken[o + 2] = 0x93;
      }
    }
    final s1 = scoreSkinAesthetics(real).symmetry;
    final s2 = scoreSkinAesthetics(broken).symmetry;
    expect(s1, greaterThan(s2));
    expect((s1 - s2), greaterThan(0.05));
  });

  test('短数组不抛异常', () {
    final s = scoreSkinAesthetics(Uint8List(16));
    expect(s.total, 0);
  });
}
