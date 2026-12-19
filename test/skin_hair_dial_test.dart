/// 生成链路上的「发型形状档」测试。
///
/// 归一化会把模型不写的 hairLength / hairVolume 按角色名散开；这里钉住四件事：
/// 同一角色稳定、不同角色确实拉开、短发系不被拉长、模型给的合法值不被覆盖。
library;

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/recipe_generator.dart';
import 'package:mc_localizer_flutter/core/skin_recipe.dart';
import 'package:mc_localizer_flutter/launcher/pixel_skin_painter.dart';
import 'package:mc_localizer_flutter/launcher/skin_turnaround.dart';

const Map<String, String> _pal = {
  'skin': '#E8BD93',
  'hair': '#4A3325',
  'cloth': '#2E6B4F',
  'dark': '#1F4A36',
  'accent': '#D9A441',
};

SkinRecipe _gen(String name,
    {String style = 'short', Object? length, Object? volume}) {
  final head = <String, dynamic>{'hairStyle': style, 'hairHex': 'hair'};
  if (length != null) head['hairLength'] = length;
  if (volume != null) head['hairVolume'] = volume;
  return normalizeEnumFields(parseRecipeResponse(jsonEncode({
    'name': name,
    'palette': _pal,
    'head': head,
    'body': {'base': 'cloth'},
    'legs': {'base': 'dark'},
  })));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('同一角色两次归一化取值相同', () {
    final a = _gen('绿林游侠');
    final b = _gen('绿林游侠');
    expect(a.head.hairLength, b.head.hairLength);
    expect(a.head.hairVolume, b.head.hairVolume);
  });

  test('12 个同发型角色至少散成 4 组形状', () {
    const names = [
      '绿林游侠', '熔岩铁匠', '霜原猎手', '沙丘游商', '海底祭司', '雾林药师',
      '铁塔卫兵', '夜巡刺客', '雪线信使', '盐湖渔夫', '旧城修表匠', '山道向导',
    ];
    final seen = <String>{};
    for (final n in names) {
      final r = _gen(n, style: 'part');
      seen.add(
          '${r.head.hairLength.toStringAsFixed(2)}/${r.head.hairVolume.toStringAsFixed(2)}');
    }
    expect(seen.length, greaterThanOrEqualTo(4),
        reason: '同一种发型的 12 个角色不该只有一套形状');
  });

  test('短发系不会被拉成过肩长发', () {
    // 这些风格不受 dilateHairBudget 稀释，最终风格就是请求的那个。
    for (final style in ['crop', 'mohawk', 'slick', 'swept', 'spiky', 'bowl']) {
      for (final n in ['甲', '乙', '丙', '丁', '戊', '己']) {
        final r = _gen(n, style: style);
        expect(r.head.hairStyle, style);
        expect(r.head.hairLength, lessThanOrEqualTo(0.15),
            reason: '$style 属于短发系，发长必须贴着 0');
      }
    }
  });

  test('长发系允许更长的档位', () {
    var longest = 0.0;
    for (final n in ['甲', '乙', '丙', '丁', '戊', '己', '庚', '辛']) {
      final v = _gen(n, style: 'longpart').head.hairLength;
      if (v > longest) longest = v;
    }
    expect(longest, greaterThanOrEqualTo(0.35),
        reason: '长发系应该能取到中长档');
  });

  test('模型给了非 0 的合法值就尊重它', () {
    final r = _gen('绿林游侠', style: 'bob', length: 0.9, volume: -0.8);
    expect(r.head.hairLength, closeTo(0.9, 1e-9));
    expect(r.head.hairVolume, closeTo(-0.8, 1e-9));
  });

  test('模型照抄 0 时按名字补档', () {
    final a = _gen('熔岩铁匠', style: 'bob', length: 0, volume: 0);
    final base = _gen('熔岩铁匠', style: 'bob');
    expect(a.head.hairLength, base.head.hairLength);
    expect(a.head.hairVolume, base.head.hairVolume);
  });

  test('hairStyle=none 时不带形状档', () {
    final r = _gen('无发者', style: 'none', length: 0.7, volume: 0.5);
    expect(r.head.hairLength, 0.0);
    expect(r.head.hairVolume, 0.0);
  });

  test('两个不同角色的短发成品贴图确实不同', () async {
    final a = await paintPixelSkin(_gen('甲士', style: 'short'));
    final b = await paintPixelSkin(_gen('乙士', style: 'short'));
    // 头部区域必须存在差异（发量档至少会动一行发际线）。
    final ra = await decodePngToRgba(a);
    final rb = await decodePngToRgba(b);
    var diff = 0;
    for (var y = 8; y < 16; y++) {
      for (var x = 8; x < 16; x++) {
        final i = (y * 64 + x) * 4;
        if (ra.rgba[i] != rb.rgba[i] || ra.rgba[i + 1] != rb.rgba[i + 1]) {
          diff++;
        }
      }
    }
    expect(diff, greaterThan(0), reason: '同发型不同角色应能看出区别');
  });
}
