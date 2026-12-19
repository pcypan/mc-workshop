/// 嘴宽 / 眼距两个五官形状档的测试。
///
/// 只钉四件事：默认 0 不改变既有像素；两个档位真的挪到了该挪的地方；
/// 内收档把眼宽收到 1px（否则两眼粘连）；解析与往返不掉值。
library;

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/skin_recipe.dart';
import 'package:mc_localizer_flutter/launcher/pixel_skin_painter.dart';
import 'dart:typed_data';
import 'package:mc_localizer_flutter/launcher/skin_turnaround.dart';

const Map<String, dynamic> _palette = {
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

Map<String, dynamic> _recipe({
  double? mouthWidth,
  double? eyeGap,
  String shading = 'ramp',
  String eyeStyle = 'lidded',
}) =>
    {
      'name': '绿林游侠',
      'shading': shading,
      'noise': 0.0,
      'palette': _palette,
      'head': {
        'base': 'skin',
        'hairStyle': 'slick',
        'hairHex': 'hair',
        'brow': 'hair',
        'mouth': 'trim',
        'mouthStyle': 'line',
        'eye': 'eye',
        'eyeStyle': eyeStyle,
        'jaw': 'skinShade',
        if (mouthWidth != null) 'mouthWidth': mouthWidth,
        if (eyeGap != null) 'eyeGap': eyeGap,
      },
      'body': {'base': 'base', 'chest': 'light', 'lower': 'dark'},
      'arms': {'base': 'base', 'side': 'dark'},
      'legs': {'base': 'dark', 'boot': 'trim'},
      'outer': {'hat': 'none', 'jacket': 'base'},
    };

Future<({Uint8List rgba, int width, int height})> _px(
    Map<String, dynamic> json) async {
  final png = await paintPixelSkin(SkinRecipe.fromJson(json));
  return decodePngToRgba(png);
}

double _lumAt(Uint8List rgba, int x, int y) {
  final i = (y * 64 + x) * 4;
  return (0.299 * rgba[i] + 0.587 * rgba[i + 1] + 0.114 * rgba[i + 2]) / 255;
}

/// 矩形里「暗像素」个数——眼睛/嘴在这套配色里都是深色，肤色是浅色。
int _darkCount(Uint8List rgba, int x, int y, int w, int h) {
  var n = 0;
  for (var r = y; r < y + h; r++) {
    for (var c = x; c < x + w; c++) {
      if (_lumAt(rgba, c, r) < 0.30) n++;
    }
  }
  return n;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('不写两个字段 / 写成 0，ramp 与 flat 都逐字节相同', () async {
    for (final shading in ['ramp', 'flat']) {
      final none = await paintPixelSkin(SkinRecipe.fromJson(
          _recipe(shading: shading)));
      final zero = await paintPixelSkin(SkinRecipe.fromJson(
          _recipe(mouthWidth: 0, eyeGap: 0, shading: shading)));
      expect(zero, equals(none), reason: '$shading 路径默认值必须不变');
    }
  });

  test('嘴宽档真的改嘴的像素数', () async {
    final wide = await _px(_recipe(mouthWidth: 1.0));
    final narrow = await _px(_recipe(mouthWidth: -1.0));
    // 嘴在 14/15 两行、x8..15 内。
    final w = _darkCount(wide.rgba, 8, 14, 8, 2);
    final n = _darkCount(narrow.rgba, 8, 14, 8, 2);
    expect(w, greaterThan(n), reason: '宽档的嘴应比窄档多占像素');
  });

  test('眼距外扩：眼睛挪到脸的两端', () async {
    final base = await _px(_recipe());
    final wide = await _px(_recipe(eyeGap: 1.0));
    // 脸左右边列 x8 / x15：默认不该有眼睛，外扩后应该有。
    int edgeDark(rgba) =>
        _darkCount(rgba, 8, 11, 1, 3) + _darkCount(rgba, 15, 11, 1, 3);
    expect(edgeDark(base.rgba), 0, reason: '默认眼距不占最外侧两列');
    expect(edgeDark(wide.rgba), greaterThan(0), reason: '外扩后眼睛应到 x8/x15');
  });

  test('眼距内收：眼宽收到 1px，鼻梁两侧留白变多', () async {
    final base = await _px(_recipe());
    final narrow = await _px(_recipe(eyeGap: -1.0));
    // 默认每只眼 2px（x9–10 / x13–14）；内收后只剩 x9 / x13 一格。
    expect(_darkCount(base.rgba, 10, 11, 1, 2), greaterThan(0),
        reason: '默认左眼占到 x10');
    expect(_darkCount(base.rgba, 9, 11, 1, 2), greaterThan(0));
    expect(_darkCount(narrow.rgba, 9, 11, 1, 2), greaterThan(0),
        reason: '内收档左眼仍在 x9');
    expect(_darkCount(narrow.rgba, 10, 11, 1, 2), 0,
        reason: '内收档左眼只占 1px，x10 应回到肤色');
    expect(_darkCount(narrow.rgba, 13, 11, 1, 2), greaterThan(0),
        reason: '内收档右眼仍在 x13');
    expect(_darkCount(narrow.rgba, 14, 11, 1, 2), 0,
        reason: '内收档右眼只占 1px，x14 应回到肤色');
    // 鼻梁 x11 / x12 任何档位都不能被眼睛占成深色横带。
    expect(_darkCount(narrow.rgba, 11, 11, 2, 3), 0);
  });

  test('解析：字符串可用、越界夹住、往返保留', () {
    Map<String, dynamic> head(Object? mw, Object? gap) {
      final r = _recipe();
      r['head'] = {
        'hairStyle': 'slick',
        'hairHex': 'hair',
        'brow': 'hair',
        'mouth': 'trim',
        'eye': 'eye',
        'eyeStyle': 'lidded',
        'mouthWidth': mw,
        'eyeGap': gap,
      };
      return r;
    }

    expect(SkinRecipe.fromJson(head(0.5, -0.5)).head.mouthWidth,
        closeTo(0.5, 1e-9));
    expect(SkinRecipe.fromJson(head('0.25', '0.75')).head.eyeGap,
        closeTo(0.75, 1e-9));
    expect(SkinRecipe.fromJson(head(7.0, -7.0)).head.mouthWidth, 1.0);
    expect(SkinRecipe.fromJson(head(7.0, -7.0)).head.eyeGap, -1.0);
    expect(SkinRecipe.fromJson(head('x', 'x')).head.mouthWidth, 0.0);

    final r = SkinRecipe.fromJson(head(0.5, 1.0));
    final back = SkinRecipe.fromJson(
        jsonDecode(jsonEncode(r.toJson())) as Map<String, dynamic>);
    expect(back.head.mouthWidth, closeTo(0.5, 1e-9));
    expect(back.head.eyeGap, closeTo(1.0, 1e-9));
  });

  test('同一档位两次生成一致', () async {
    final a = await paintPixelSkin(
        SkinRecipe.fromJson(_recipe(mouthWidth: 0.5, eyeGap: -1.0)));
    final b = await paintPixelSkin(
        SkinRecipe.fromJson(_recipe(mouthWidth: 0.5, eyeGap: -1.0)));
    expect(a, equals(b));
  });
}
