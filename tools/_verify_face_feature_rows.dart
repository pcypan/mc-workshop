// 量化复核：每个面部特征变体改动的像素**落在哪几行**。
//
// 光看「变了几个像素」不够——要确认改动落在正确的语义行上：
//   eyeShape / pupilStyle / 异色瞳 → 只能落在 row 9..13（眼睛区）
//   faceAccent                     → 只能落在 row 9
//   jawStyle                       → 只能落在 row 14..15
// 落错行说明坐标写错了，即使「有变化」也是坏改动。
//
// 用法：flutter test tools/_verify_face_feature_rows.dart
import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';

import 'package:mc_localizer_flutter/core/recipe_generator.dart';
import 'package:mc_localizer_flutter/core/skin_recipe.dart';
import 'package:mc_localizer_flutter/launcher/pixel_skin_painter.dart';

Map<String, dynamic> _base() => {
      'name': 'Face Base',
      'palette': {
        'base': '#7A8CA8',
        'dark': '#3A4354',
        'light': '#C9D4E2',
        'accent': '#E0B45C',
        'accent2': '#5C87C0',
        'eye': '#3FA9D8',
        'glow': '#F5E27A',
        'trim': '#232833',
        'skin': '#E8BC96',
        'hair': '#3B2E28',
        'cloth': '#5A6B82',
      },
      'head': {
        'base': 'skin',
        'crest': 'none',
        'crestStyle': 'none',
        'foreheadGem': 'none',
        'eyeStyle': 'detailed',
        'eye': 'eye',
        'jaw': '#C99A76',
        'brow': 'trim',
        'mouth': 'trim',
        'mouthStyle': 'line',
        'blush': 'none',
        'nose': 'none',
        'scar': 'none',
        'beard': 'none',
      },
      'body': {
        'base': 'cloth',
        'chest': 'accent2',
        'side': 'dark',
        'inner': 'none',
        'emblem': 'accent',
        'lower': 'dark',
        'pattern': 'none',
      },
      'arms': {'base': 'cloth', 'shoulder': 'dark', 'side': 'dark'},
      'legs': {'base': 'cloth', 'center': 'none', 'side': 'dark'},
      'outer': {
        'hat': 'none',
        'hatStyle': 'none',
        'jacket': 'none',
        'sleeves': 'none',
        'pants': 'none',
        'glasses': 'none',
        'rampSteps': 5,
      },
      'cape': {'enabled': false},
    };

SkinRecipe _with(Map<String, dynamic> ov) {
  final j = _base();
  final h = Map<String, dynamic>.from(j['head'] as Map);
  h.addAll(ov);
  j['head'] = h;
  return normalizeRenderFields(
    ensurePatternFromDescription(
      normalizeEnumFields(
        ensureInnerDetail(parseRecipeResponse(jsonEncode(j))),
      ),
      'Face Base',
    ),
  );
}

Future<Uint8List> _render(SkinRecipe r) async {
  final png = await paintPixelSkin(r);
  final codec = await ui.instantiateImageCodec(Uint8List.fromList(png));
  final frame = await codec.getNextFrame();
  final data = await frame.image.toByteData(format: ui.ImageByteFormat.rawRgba);
  frame.image.dispose();
  return data!.buffer.asUint8List();
}

/// 返回 {行号: 该行变化像素数}
Map<int, int> _rowsChanged(Uint8List a, Uint8List b) {
  final m = <int, int>{};
  for (var y = 8; y < 16; y++) {
    for (var x = 8; x < 16; x++) {
      final i = (y * 64 + x) * 4;
      for (var c = 0; c < 3; c++) {
        if (a[i + c] != b[i + c]) {
          m[y] = (m[y] ?? 0) + 1;
          break;
        }
      }
    }
  }
  return m;
}

void main() {
  test('每个面部变体的改动必须落在正确的行', () async {
    final baseImg = await _render(_with(const {}));

    // 变体 -> 允许改动的行集合
    final cases = <String, ({Map<String, dynamic> ov, Set<int> rows})>{
      'faceAccent': (ov: const {'faceAccent': 'glow'}, rows: {9}),
      'jaw round': (ov: const {'jawStyle': 'round'}, rows: {14, 15}),
      'jaw jawline': (ov: const {'jawStyle': 'jawline'}, rows: {14, 15}),
      'jaw chin': (ov: const {'jawStyle': 'chin'}, rows: {14, 15}),
      'eye almond': (ov: const {'eyeShape': 'almond'}, rows: {9, 10, 11, 12, 13}),
      'eye wide': (ov: const {'eyeShape': 'wide'}, rows: {9, 10, 11, 12, 13}),
      'eye half': (ov: const {'eyeShape': 'half'}, rows: {9, 10, 11, 12, 13}),
      'eye sharp': (ov: const {'eyeShape': 'sharp'}, rows: {9, 10, 11, 12, 13}),
      'eye round': (ov: const {'eyeShape': 'round'}, rows: {9, 10, 11, 12, 13}),
      'pupil vertical': (ov: const {'pupilStyle': 'vertical'}, rows: {9, 10, 11, 12, 13}),
      'pupil round': (ov: const {'pupilStyle': 'round'}, rows: {9, 10, 11, 12, 13}),
      'pupil none': (ov: const {'pupilStyle': 'none'}, rows: {9, 10, 11, 12, 13}),
      'heterochromia': (ov: const {'eyeColorL': 'glow', 'eyeColorR': 'accent'},
          rows: {9, 10, 11, 12, 13}),
    };

    for (final e in cases.entries) {
      final img = await _render(_with(e.value.ov));
      final rows = _rowsChanged(baseImg, img);
      final bad = rows.keys.where((y) => !e.value.rows.contains(y)).toList();
      // ignore: avoid_print
      print('${e.key.padRight(16)} 改动行 = ${rows.entries.map((x) => 'r${x.key}:${x.value}').join(' ')}');
      expect(rows, isNotEmpty, reason: '${e.key} 零变化');
      expect(bad, isEmpty, reason: '${e.key} 改到了不该改的行 $bad');
    }
  }, timeout: const Timeout(Duration(minutes: 5)));
}
