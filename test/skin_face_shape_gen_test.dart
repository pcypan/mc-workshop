/// 生成链路上的「嘴宽 / 眼距」散档测试。
library;

import 'dart:convert';
import 'dart:typed_data';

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

SkinRecipe _gen(String name, {Object? mouthWidth, Object? eyeGap}) {
  final head = <String, dynamic>{
    'hairStyle': 'slick',
    'hairHex': 'hair',
    'eyeStyle': 'lidded',
    'mouth': 'dark',
  };
  if (mouthWidth != null) head['mouthWidth'] = mouthWidth;
  if (eyeGap != null) head['eyeGap'] = eyeGap;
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
    expect(a.head.mouthWidth, b.head.mouthWidth);
    expect(a.head.eyeGap, b.head.eyeGap);
  });

  test('12 个角色里嘴宽与眼距都出现了非 0 档', () {
    const names = [
      '绿林游侠', '熔岩铁匠', '霜原猎手', '沙丘游商', '海底祭司', '雾林药师',
      '铁塔卫兵', '夜巡刺客', '雪线信使', '盐湖渔夫', '旧城修表匠', '山道向导',
    ];
    var mouthNonZero = 0;
    final gaps = <double>{};
    for (final n in names) {
      final r = _gen(n);
      print('$n mw=${r.head.mouthWidth} gap=${r.head.eyeGap}');
      if (r.head.mouthWidth != 0) mouthNonZero++;
      gaps.add(r.head.eyeGap);
    }
    expect(mouthNonZero, greaterThanOrEqualTo(3), reason: '嘴宽应真的散开');
    expect(gaps.length, greaterThanOrEqualTo(2), reason: '眼距应至少两档');
    expect(gaps.any((g) => g != 0), isTrue, reason: '不能全是标准眼距');
  });

  test('模型给了非 0 值就尊重，照抄 0 时按名字补档', () {
    final explicit = _gen('绿林游侠', mouthWidth: 0.6, eyeGap: 1.0);
    expect(explicit.head.mouthWidth, closeTo(0.6, 1e-9));
    expect(explicit.head.eyeGap, closeTo(1.0, 1e-9));

    final zero = _gen('绿林游侠', mouthWidth: 0, eyeGap: 0);
    final base = _gen('绿林游侠');
    expect(zero.head.mouthWidth, base.head.mouthWidth);
    expect(zero.head.eyeGap, base.head.eyeGap);
  });

  test('眼距外扩与内收的成品贴图确实不同', () async {
    // 这里绕开 normalizeEnumFields（它会把 0 当「没信息」再散档），
    // 直接用 fromJson 构造，确保三档是字面值。
    Future<({Uint8List rgba, int width, int height})> px(double gap) async =>
        decodePngToRgba(await paintPixelSkin(SkinRecipe.fromJson({
          'name': '甲士',
          'palette': _pal,
          'head': {
            'hairStyle': 'slick',
            'hairHex': 'hair',
            'eyeStyle': 'lidded',
            'mouth': 'dark',
            'eyeGap': gap,
          },
          'body': {'base': 'cloth'},
          'legs': {'base': 'dark'},
        })));
    final standard = await px(0.0);
    final wide = await px(1.0);
    final narrow = await px(-1.0);
    int diff(a, b) {
      var n = 0;
      for (var i = 0; i < 64 * 64 * 4; i += 4) {
        if (a.rgba[i] != b.rgba[i] ||
            a.rgba[i + 1] != b.rgba[i + 1] ||
            a.rgba[i + 2] != b.rgba[i + 2]) {
          n++;
        }
      }
      return n;
    }

    expect(diff(standard, wide), greaterThan(0));
    expect(diff(standard, narrow), greaterThan(0));
  });
}
