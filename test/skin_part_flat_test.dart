/// 逐部件单色预检：钉「真皮肤不误伤、平色一定拦」。
library;

import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/skin_part_flat.dart';
import 'package:mc_localizer_flutter/core/skin_recipe.dart';
import 'package:mc_localizer_flutter/core/skin_uv_layout.dart';
import 'package:mc_localizer_flutter/launcher/pixel_skin_painter.dart';
import 'package:mc_localizer_flutter/launcher/skin_turnaround.dart'
    show decodePngToRgba;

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
  return (await decodePngToRgba(await paintPixelSkin(recipe))).rgba;
}

Uint8List _flatFill(int r, int g, int b) {
  final out = Uint8List(64 * 64 * 4);
  for (var i = 0; i < 64 * 64; i++) {
    out[i * 4] = r;
    out[i * 4 + 1] = g;
    out[i * 4 + 2] = b;
    out[i * 4 + 3] = 255;
  }
  return out;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('整片纯色的贴图被判出多个平色面', () {
    final flats = flatSkinParts(_flatFill(46, 107, 79));
    expect(flats.length, greaterThanOrEqualTo(5));
    expect(flats.first.topShare, greaterThan(0.95));
    expect(flats.map((f) => f.label), contains('body.front'));
  });

  test('真皮肤不会被误判成平色', () async {
    final flats = flatSkinParts(await _realSkin());
    expect(flats, isEmpty,
        reason: '带 ramp 的皮肤每个部位都有多层颜色：${flats.join(', ')}');
  });

  test('比例算式：纯色面 distinct=1、topShare=1', () {
    final s = partFlatStats(_flatFill(10, 20, 30), 'body', SkinFace.front);
    expect(s.distinct, 1);
    expect(s.topShare, 1);
    expect(s.flat, isTrue);
  });

  test('两色各半不算平（有分区但没明暗）', () {
    final rgba = Uint8List(64 * 64 * 4);
    final r = skinFaceRect('body', SkinFace.front);
    for (var y = r.y; y < r.y + r.h; y++) {
      for (var x = r.x; x < r.x + r.w; x++) {
        final o = (y * 64 + x) * 4;
        final upper = y < r.y + r.h ~/ 2;
        rgba[o] = upper ? 0x2E : 0x1F;
        rgba[o + 1] = upper ? 0x6B : 0x4A;
        rgba[o + 2] = upper ? 0x4F : 0x36;
        rgba[o + 3] = 255;
      }
    }
    final s = partFlatStats(rgba, 'body', SkinFace.front);
    expect(s.distinct, 2);
    expect(s.flat, isFalse, reason: '一色只占一半，不能算「一整块平色」');
  });

  test('外层没画（全透明）不算平', () {
    // 全透明贴图：外层那一块一个不透明像素都没有，属于「没穿外套」而不是画糊了。
    final s = partFlatStats(
        Uint8List(64 * 64 * 4), 'head', SkinFace.back,
        outer: true);
    expect(s.opaque, 0);
    expect(s.flat, isFalse);
  });
}
