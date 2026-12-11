// 验证 SkinRecipe.toJson → fromJson 往返是否无损。
//
// ## 为什么要单独验这个
//
// 上一个脚本要靠「toJson → 改 outer → fromJson」构造对照组，这样才能保证
// 两边只有 limb 造型不同。但如果 toJson 漏了字段，fromJson 回来就全是缺省值，
// 整个配方都变了——那测出来的差异跟 armStyle 毫无关系，结论会完全错。
//
// 实测已经看到 head/body 也跟着变了，这个可能性必须先排除。
//
// 用法：flutter test tools/verify_recipe_roundtrip.dart
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/skin_recipe.dart';

void main() {
  test('toJson → fromJson 往返无损', () {
    final json =
        jsonDecode(File('D:/MCWorkshop/_limb_short_tshirt.json').readAsStringSync())
            as Map<String, dynamic>;
    final r1 = SkinRecipe.fromJson(json);
    final j2 = r1.toJson();
    final r2 = SkinRecipe.fromJson(j2);

    // 逐字段比对外层，找出任何不等的地方。
    String norm(Map<String, dynamic> m) =>
        const JsonEncoder.withIndent('  ').convert(m);

    final a = norm(json);
    final b = norm(j2);

    if (a != b) {
      // ignore: avoid_print
      print('⚠ 往返后 JSON 不一致');
      final la = a.split('\n');
      final lb = b.split('\n');
      final n = la.length > lb.length ? la.length : lb.length;
      for (var i = 0; i < n; i++) {
        final x = i < la.length ? la[i] : '<无>';
        final y = i < lb.length ? lb[i] : '<无>';
        if (x != y) {
          // ignore: avoid_print
          print('  第${i + 1}行: 原=$x  往返后=$y');
        }
      }
    } else {
      // ignore: avoid_print
      print('✓ 往返 JSON 完全一致（${json.keys.length} 个顶层键）');
    }

    // 关键字段抽样确认没被默认值覆盖。
    expect(r2.outer.armStyle, r1.outer.armStyle);
    expect(r2.outer.legStyle, r1.outer.legStyle);
    expect(r2.outer.rampSteps, r1.outer.rampSteps);
    expect(r2.outer.edgeLight, r1.outer.edgeLight);
    expect(r2.outer.recess, r1.outer.recess);
    expect(r2.outer.garmentStyle, r1.outer.garmentStyle);
    expect(r2.colorLimit, r1.colorLimit);
    expect(r2.arms.side, r1.arms.side);
    expect(r2.arms.wrist, r1.arms.wrist);
    expect(r2.arms.lower, r1.arms.lower);
    expect(r2.head.jawStyle, r1.head.jawStyle);
    expect(r2.head.eyeShape, r1.head.eyeShape);
    expect(r2.head.pupilStyle, r1.head.pupilStyle);
    expect(r2.head.faceAccent, r1.head.faceAccent);

    // ignore: avoid_print
    print('armStyle=${r2.outer.armStyle} legStyle=${r2.outer.legStyle} '
        'rampSteps=${r2.outer.rampSteps} edgeLight=${r2.outer.edgeLight} '
        'recess=${r2.outer.recess}');

    expect(a, b, reason: 'toJson/fromJson 往返丢了字段');
  });
}
