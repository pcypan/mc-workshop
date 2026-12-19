/// 程序化笔触：布料褶皱与金属亮边。
///
/// 只钉三件事：褶皱真的落在布料上、金属上下边真的分开、皮肤区一格不动。
library;

import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/launcher/pixel_skin_painter.dart';

const int _fabricArgb = 0xFF2E6B4F; // 布
const int _metalArgb = 0xFFD9A441; // 金属扣

ui.Color _c(int argb) => ui.Color(argb);

int _argb(PixelBuffer b, int x, int y) => b.get(x, y)!.toARGB32();

int _lum(int argb) =>
    (((argb >> 16) & 0xFF) * 299 +
        ((argb >> 8) & 0xFF) * 587 +
        (argb & 0xFF) * 114) ~/
    1000;

void main() {
  test('布料褶皱在躯干正面留下暗痕，且只在布料上', () {
    final b = PixelBuffer();
    b.fill(0, 0, 64, 64, _c(_fabricArgb));
    // 胸口一块金属扣
    b.fill(23, 24, 2, 3, _c(_metalArgb));
    final roles = [(argb: _metalArgb, material: kNoiseMetal)];

    applyMaterialStrokes(b, roles: roles, salt: 1234);

    var darkenedFabric = 0;
    for (var y = 20; y < 32; y++) {
      for (var x = 20; x < 28; x++) {
        final v = _argb(b, x, y);
        if (v == _metalArgb) continue;
        if (_lum(v) < _lum(_fabricArgb)) darkenedFabric++;
      }
    }
    expect(darkenedFabric, greaterThanOrEqualTo(4), reason: '应有一道折痕');

    // 皮肤区（头部 8..15）不在这批矩形里，一格都不该动。
    for (var y = 8; y < 16; y++) {
      for (var x = 8; x < 16; x++) {
        expect(_argb(b, x, y), _fabricArgb);
      }
    }
  });

  test('金属顶边提亮、底边压暗', () {
    final b = PixelBuffer();
    b.fill(0, 0, 64, 64, _c(_fabricArgb));
    b.fill(23, 24, 2, 4, _c(_metalArgb));
    final roles = [(argb: _metalArgb, material: kNoiseMetal)];

    applyMaterialStrokes(b, roles: roles, salt: 99);

    final top = _argb(b, 23, 24);
    final bottom = _argb(b, 23, 27);
    expect(_lum(top), greaterThan(_lum(_metalArgb)), reason: '顶边要有高光');
    expect(_lum(bottom), lessThan(_lum(_metalArgb)), reason: '底边要压暗');
  });

  test('没有金属角色时不画亮边，只有布料褶皱', () {
    final b = PixelBuffer();
    b.fill(0, 0, 64, 64, _c(_fabricArgb));
    const roles = <({int argb, String material})>[];
    applyMaterialStrokes(b, roles: roles, salt: 7);
    // 折痕存在（有暗像素），但没有比布料更亮的像素（亮边只属于金属）。
    var dark = 0;
    var bright = 0;
    for (var y = 20; y < 32; y++) {
      for (var x = 20; x < 28; x++) {
        final l = _lum(_argb(b, x, y));
        if (l < _lum(_fabricArgb)) dark++;
        if (l > _lum(_fabricArgb)) bright++;
      }
    }
    expect(dark, greaterThan(0));
    // 折痕下侧会有一格提亮，但那是布料自身的明暗，不是金属亮边。
    expect(bright, lessThanOrEqualTo(12));
  });

  test('同一份像素 + 同一 salt 连跑两次结果一致', () {
    PixelBuffer build() {
      final b = PixelBuffer();
      b.fill(0, 0, 64, 64, _c(_fabricArgb));
      b.fill(23, 24, 2, 4, _c(_metalArgb));
      applyMaterialStrokes(
          b, roles: [(argb: _metalArgb, material: kNoiseMetal)], salt: 42);
      return b;
    }

    final a = build();
    final c = build();
    for (var y = 0; y < 64; y += 3) {
      for (var x = 0; x < 64; x += 3) {
        expect(_argb(a, x, y), _argb(c, x, y));
      }
    }
  });
}
