/// 同族配色变体：一份配方 + 一组色相/明度偏移 → 一族造型一致的 NPC。
///
/// 借用的是 Texel「families」的思路，但只用它真正划算的那一半：**只换色，
/// 不重新设计**。同一批怪物 / 同一支队伍 / 同一阵营的 NPC，造型完全一样、
/// 配色区分，是像素皮肤里最常见的需求；而这些变体完全在本地算，不调模型、
/// 不花额度、不用等。
///
/// 刻意不做的事：
/// - 不重排零件、不改接缝、不动 shading —— 一变零件就不像「同族」了；
/// - 不动肤色（`skin` / 脸相关色键）：把肤色转到绿色只会画出一脸病态；
/// - 不动低饱和色（黑、白、灰、深棕）：这些是描边、头发、眼白，转色相等于
///   把黑线变成彩线，整张图的「硬边像素感」立刻崩掉。
library;

import 'package:flutter/painting.dart' show Color, HSLColor;

import 'skin_recipe.dart';

/// 每个变体的色相偏移（度），按序号循环取用。
///
/// 取 24° 起步而不是 30°/60°：环状色相里 24° 刚好是「一眼看出不同、又不
/// 会觉得换了个角色」的距离。符号交替，避免三个变体都往同一侧偏、看起来
/// 像同一条色带上的渐变色。
const List<double> kFamilyHueSteps = [24, -24, 48, -48, 72, -72];

/// 生成 [count] 个同族变体（不含原始那一张）。
///
/// [spread] 是整体色相偏移，用来给不同队伍错开（0 表示第 1 个变体就是 +24°）。
/// 返回顺序与色相偏移一致，名称后缀 `·A` `·B` …，方便在历史里认出同族。
List<SkinRecipe> familyVariants(
  SkinRecipe base, {
  int count = 3,
  double spread = 0,
}) {
  final n = count.clamp(1, kFamilyHueSteps.length);
  return [
    for (var i = 0; i < n; i++)
      _withPalette(
        base,
        shiftPaletteHue(base.palette, kFamilyHueSteps[i] + spread, i),
        '${base.name}·${String.fromCharCode(65 + i)}',
      ),
  ];
}

/// 把整份配色按同一套规则整体偏移：色相平移 + 轻微明度错位。
///
/// 同族变体和「同批去撞脸」共用同一套保护键规则，所以这里是公开的。
Map<String, String> shiftPaletteHue(
  Map<String, String> palette,
  double hueShift, [
  int index = 0,
]) {
  final out = <String, String>{};
  for (final e in palette.entries) {
    final c = _parseHex(e.value);
    if (c == null) {
      out[e.key] = e.value; // 非 hex 的色名留给渲染层自己回退
      continue;
    }
    if (_isProtectedKey(e.key)) {
      out[e.key] = e.value;
      continue;
    }
    final hsl = HSLColor.fromColor(c);
    if (hsl.saturation < 0.12) {
      out[e.key] = e.value; // 黑/白/灰/深棕：描边与头发，不参与转色
      continue;
    }
    // 明度按序号轻微错开（+3% / -3% / +6%…），避免三个变体只有色相不同、
    // 在小尺寸下看起来亮度完全一样。
    final dl = ((index % 3) - 1) * 0.03;
    out[e.key] = _toHex(
      hsl
          .withHue((hsl.hue + hueShift) % 360)
          .withLightness((hsl.lightness + dl).clamp(0.08, 0.94))
          .toColor(),
    );
  }
  return out;
}

/// 这些键代表「人」而不是「衣服」：肤色、眼睛、牙/眼白。转了就不是同一个人了。
bool _isProtectedKey(String key) {
  final k = key.toLowerCase();
  return k.contains('skin') ||
      k.contains('face') ||
      k == 'eye' ||
      k == 'eyewhite' ||
      k == 'teeth' ||
      k == 'mouth';
}

SkinRecipe _withPalette(
  SkinRecipe base,
  Map<String, String> palette,
  String name,
) {
  // 用 toJson/fromJson 往返而不是手搓构造函数：配方有十几个字段，手搓容易
  // 漏字段（漏了 shadeK / noise 这类就会让变体和原图质感不一致）。
  final json = base.toJson();
  json['name'] = name;
  json['palette'] = palette;
  return SkinRecipe.fromJson(json);
}

Color? _parseHex(String raw) {
  var s = raw.trim();
  if (s.startsWith('#')) s = s.substring(1);
  if (s.length == 3) {
    s = s.split('').map((ch) => '$ch$ch').join();
  }
  if (s.length != 6 && s.length != 8) return null;
  final v = int.tryParse(s, radix: 16);
  if (v == null) return null;
  return s.length == 6 ? Color(0xFF000000 | v) : Color(v);
}

String _toHex(Color c) {
  String h(int v) => v.toRadixString(16).padLeft(2, '0').toUpperCase();
  return '#${h((c.r * 255).round())}${h((c.g * 255).round())}${h((c.b * 255).round())}';
}
