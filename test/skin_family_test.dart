/// 同族变体：形状不许变、肤色不许变、颜色必须变。
library;

import 'package:flutter/painting.dart' show Color, HSLColor;
import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/recipe_generator.dart';
import 'package:mc_localizer_flutter/core/skin_family.dart';
import 'package:mc_localizer_flutter/core/skin_recipe.dart';
import 'package:mc_localizer_flutter/launcher/pixel_skin_painter.dart';
import 'package:mc_localizer_flutter/launcher/skin_turnaround.dart'
    show decodePngToRgba;

Future<List<int>> _rgba(SkinRecipe r) async =>
    (await decodePngToRgba(await paintPixelSkin(r))).rgba;

void main() {
  final base = canonicalRecipeFor('迪迦')!;

  test('生成 3 个变体：名称带后缀、色键齐全', () {
    final v = familyVariants(base, count: 3);
    expect(v.length, 3);
    expect(v.map((e) => e.name).toList(),
        ['${base.name}·A', '${base.name}·B', '${base.name}·C']);
    for (final r in v) {
      expect(r.palette.keys.toSet(), base.palette.keys.toSet());
    }
  });

  test('肤色 / 眼睛 / 低饱和描边保持不动', () {
    for (final r in familyVariants(base, count: 3)) {
      for (final key in ['skin', 'eye']) {
        if (!base.palette.containsKey(key)) continue;
        expect(r.palette[key], base.palette[key], reason: '$key 不该被转色');
      }
      // 深色描边（饱和度 < 0.12）必须原样保留，否则黑线会变成彩线。
      for (final e in base.palette.entries) {
        final c = HSLColor.fromColor(_hex(e.value)!);
        if (c.saturation < 0.12) {
          expect(r.palette[e.key], e.value, reason: '${e.key} 是低饱和色，不该被转');
        }
      }
    }
  });

  test('衣服色确实被转动了', () {
    final v = familyVariants(base, count: 1).first;
    final changed = base.palette.keys.where((k) =>
        base.palette[k] != v.palette[k] &&
        HSLColor.fromColor(_hex(base.palette[k]!)!).saturation >= 0.12);
    expect(changed, isNotEmpty, reason: '一个色都没变，等于没生成变体');
  });

  test('同一输入两次结果完全一致（不打乱、不随机）', () {
    final a = familyVariants(base, count: 3);
    final b = familyVariants(base, count: 3);
    for (var i = 0; i < a.length; i++) {
      expect(a[i].palette, b[i].palette);
    }
  });

  test('画出来：剪影一致、配色不同', () async {
    final basePx = await _rgba(base);
    final variants = familyVariants(base, count: 2);
    var baseOpaque = 0;
    for (var i = 3; i < basePx.length; i += 4) {
      if (basePx[i] > 0) baseOpaque++;
    }
    for (final v in variants) {
      final px = await _rgba(v);
      var opaque = 0;
      var diff = 0;
      for (var i = 0; i < px.length; i += 4) {
        if (px[i + 3] > 0) opaque++;
        if (px[i] != basePx[i] ||
            px[i + 1] != basePx[i + 1] ||
            px[i + 2] != basePx[i + 2]) {
          diff++;
        }
      }
      // 剪影 = 不透明像素数：变体只换色，轮廓必须一模一样。
      expect(opaque, baseOpaque, reason: '${v.name} 的轮廓和原图不一致');
      expect(diff, greaterThan(500), reason: '${v.name} 几乎没变色');
    }
  });
}

/// 测试里只需要 #RRGGBB。
Color? _hex(String raw) {
  var s = raw.trim();
  if (s.startsWith('#')) s = s.substring(1);
  if (s.length != 6 && s.length != 8) return null;
  final v = int.parse(s, radix: 16);
  return Color(s.length == 6 ? 0xFF000000 | v : v);
}
