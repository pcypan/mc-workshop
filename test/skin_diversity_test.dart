/// 同批候选「撞脸」度量与去重。只钉四件事：
///
/// 1. 距离的标定点不能漂（否则阈值一改就误伤或失效）；
/// 2. 「只换颜色 / 只换同族发型」必须判撞脸；
/// 3. 三张一模一样的批，推完必须两两拉开，且第一张原样不动；
/// 4. 推出的结果不许改角色名、不许动肤色与五官色。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/skin_batch.dart';
import 'package:mc_localizer_flutter/core/skin_diversity.dart';
import 'package:mc_localizer_flutter/core/skin_family.dart';
import 'package:mc_localizer_flutter/core/skin_recipe.dart';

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

SkinRecipe _r({
  String name = '甲士',
  String hair = 'slick',
  String garment = 'base',
  String mask = 'none',
  double len = 0,
  double vol = 0,
  double gap = 0,
  Map<String, String>? palette,
}) =>
    SkinRecipe.fromJson({
      'name': name,
      'shading': 'ramp',
      'palette': palette ?? _palette,
      'head': {
        'base': 'skin',
        'hairStyle': hair,
        'hairHex': 'hair',
        'brow': 'hair',
        'mouth': 'trim',
        'mouthStyle': 'line',
        'eye': 'eye',
        'eyeStyle': 'lidded',
        'jaw': 'skinShade',
        'maskStyle': mask,
        'hairLength': len,
        'hairVolume': vol,
        'eyeGap': gap,
      },
      'body': {'base': garment, 'chest': 'light', 'lower': 'dark'},
      'arms': {'base': garment, 'side': 'dark'},
      'legs': {'base': 'dark', 'boot': 'trim'},
      'outer': {'hat': 'none', 'jacket': 'base'},
    });

void main() {
  test('标定点：同一份为 0，换族发型约 0.20，换族+转色相过线', () {
    final base = _r();
    expect(measurePair(base, _r()).total, 0);

    final hairOnly = measurePair(base, _r(hair: 'long')).total;
    expect(hairOnly, greaterThan(0.15));
    expect(hairOnly, lessThan(kSkinBatchMinDistance),
        reason: '只换剪影、配色没动，仍算撞脸');

    final hairAndHue = measurePair(
      base,
      _r(hair: 'long', palette: shiftPaletteHue(_palette, 27)),
    ).total;
    expect(hairAndHue, greaterThanOrEqualTo(kSkinBatchMinDistance));
  });

  test('只换同族发型 / 只换衣服色号 / 只加面罩 都算撞脸', () {
    final base = _r();
    for (final other in [
      _r(hair: 'part'), // 同族：远处看不出换发型
      _r(garment: 'accent'), // 同一套色板，只是把衣服换成另一个槽位
      _r(mask: 'half'), // 遮半张脸，但配色与剪影没变
      _r(gap: -1),
      _r(len: 0.75),
    ]) {
      expect(measurePair(base, other).total, lessThan(kSkinBatchMinDistance));
    }
  });

  test('色值字面相近但色相差很远时，距离要大', () {
    final near = paletteDistance(
      const {'a': '#2E6B4F'},
      const {'a': '#2F6A50'},
    );
    final far = paletteDistance(
      const {'a': '#8C3B2E'},
      const {'a': '#2E3B8C'},
    );
    expect(near, lessThan(0.05));
    expect(far, greaterThan(0.25));
  });

  test('三张一模一样的批：推完两两拉开，第一张原样不动', () {
    final batch = [_r(), _r(), _r()];
    expect(collapsedPairs(batch).length, 3);

    final out = diversifyBatch(batch);
    expect(out.length, 3);
    expect(out[0].toJson().toString(), batch[0].toJson().toString(),
        reason: '第一张是模型首选，不许动');
    expect(collapsedPairs(out), isEmpty);
    for (final r in out) {
      expect(r.name, '甲士', reason: '去撞脸不许改角色名');
    }
  });

  test('fixed 下标不参与推动', () {
    final batch = [_r(), _r(), _r()];
    final out = diversifyBatch(batch, fixed: {1});
    expect(out[1].toJson().toString(), batch[1].toJson().toString());
    expect(out[2].toJson().toString(), isNot(batch[2].toJson().toString()));
  });

  test('推的时候不动肤色与五官色', () {
    final base = _r();
    final out = nudgeForContrast(base, 3);
    for (final k in ['skin', 'skinShade', 'eye']) {
      expect(out.palette[k], base.palette[k], reason: '$k 是「人」，不许转色');
    }
    expect(out.head.base, base.head.base);
    expect(out.head.eye, base.head.eye);
  });

  test('diversifyOutcomes 标 nudged 并保留序号与耗时', () {
    final outcomes = [
      for (var i = 0; i < 3; i++)
        SkinBatchOutcome(
          index: i,
          recipe: _r(),
          elapsedMs: 100 + i,
          fromPreset: false,
        ),
    ];
    final out = diversifyOutcomes(outcomes);
    expect(out[0].nudged, isFalse);
    expect(out[1].nudged, isTrue);
    expect(out[2].nudged, isTrue);
    expect([for (final o in out) o.index], [0, 1, 2]);
    expect([for (final o in out) o.elapsedMs], [100, 101, 102]);
    expect(collapsedPairs([for (final o in out) o.recipe!]), isEmpty);
  });

  test('单张批不触发（canonical 降级后只剩一张）', () {
    final single = [
      SkinBatchOutcome(
        index: 0,
        recipe: _r(),
        elapsedMs: 12,
        fromPreset: true,
      ),
    ];
    final out = diversifyOutcomes(single);
    expect(out.single.nudged, isFalse);
    expect(out.single.recipe!.toJson().toString(), _r().toJson().toString());
  });
}
