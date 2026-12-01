/// 部位底色回归：躯干 / 手臂 / 腿必须各自读自己的 base 字段。
///
/// 曾经的 bug：paintPixelSkin 把 head.base 当作全图兜底色传给三个绘制函数，
/// 导致配方里 body.base='cloth' / arms.base='steel' 完全不生效，
/// 所有角色无论穿什么都画成肤色底 —— 这正是「皮肤光秃秃像没穿衣服」的根因。
library;

import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/skin_recipe.dart';
import 'package:mc_localizer_flutter/launcher/pixel_skin_painter.dart';

String _hex(List<int> px, int x, int y) {
  final i = (y * 64 + x) * 4;
  return '#${px[i].toRadixString(16).padLeft(2, '0')}'
          '${px[i + 1].toRadixString(16).padLeft(2, '0')}'
          '${px[i + 2].toRadixString(16).padLeft(2, '0')}'
      .toUpperCase();
}

Future<List<int>> _paint(String json) async {
  final png = await paintPixelSkin(parseRecipeResponse(json));
  final codec = await ui.instantiateImageCodec(png);
  final frame = await codec.getNextFrame();
  final data = await frame.image.toByteData(format: ui.ImageByteFormat.rawRgba);
  return data!.buffer.asUint8List();
}

void main() {
  const json = '''
{
  "palette": {"base":"#205080","skin":"#E8BD93","dark":"#101820",
              "light":"#F0F0F0","eye":"#FFFFFF","trim":"#000000"},
  "head": {"base":"skin","eyeStyle":"none","jaw":"skin",
           "brow":"none","mouth":"none"},
  "body": {"base":"base","chest":"none","side":"none","lower":"base",
           "inner":"none","emblem":"none"},
  "arms": {"base":"base","shoulder":"none","side":"none","wrist":"none",
           "lower":"base"},
  "legs": {"base":"base","center":"none","side":"none","boot":"base",
           "trunks":"none","belt":"none"}
}
''';

  test('躯干 / 手臂 / 腿各用自己的 base，不再被 head.base 肤色覆盖', () async {
    final px = await _paint(json);
    // 正面躯干 (23,22)、右臂正面 (45,24)、右腿正面 (5,24)。
    expect(_hex(px, 23, 22), '#205080', reason: '躯干应该是衣服色');
    expect(_hex(px, 45, 24), '#205080', reason: '手臂应该是衣服色');
    expect(_hex(px, 5, 24), '#205080', reason: '腿应该是衣服色');
    // 脸仍然是肤色。
    expect(_hex(px, 11, 13), '#E8BD93');
  });

  test('旧配方只写 head.base 时仍作为兜底，像素零变化', () async {
    const legacy = '''
{
  "palette": {"base":"#C8CCD4","dark":"#969CA6","light":"#E4E7EC"},
  "head": {"base":"base","jaw":"dark"},
  "body": {"base":"none","side":"dark","lower":"dark"},
  "arms": {"base":"none","side":"none","lower":"dark"},
  "legs": {"base":"none","side":"none","boot":"dark"}
}
''';
    final px = await _paint(legacy);
    expect(_hex(px, 23, 22), '#C8CCD4');
    expect(_hex(px, 45, 24), '#C8CCD4');
    expect(_hex(px, 5, 24), '#C8CCD4');
  });
}
