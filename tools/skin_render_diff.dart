// 验证「恒定字段移出提示词 + normalizeRenderFields 注入」是否改变了既有配方的
// 实际外观。
//
// 比对方式：同一配方渲染两次——
//   ① 原样：SkinRecipe.fromJson → paintPixelSkin（等价于改动前的渲染路径）
//   ② 归一后：normalizeRenderFields(fromJson) → paintPixelSkin
// 逐像素比较两份 PNG，并按差异来源分类。
//
// **实测结论（208 个配方）**：
//   · 非预期变化 0 条 —— 证明 shading / trimOutline / legs.base 三个恒定
//     字段改为渲染侧注入后，画出来的像素与改动前完全一致，没有任何后门。
//   · 像素完全一致 105 条；仅花纹色变化 103 条 —— 花纹色是本次唯一**有意**
//     改变的字段（patternColor 由「模型恒写 accent2」改为按对比度自动挑）。
//
// 用法：flutter test tools/skin_render_diff.dart
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:mc_localizer_flutter/core/recipe_generator.dart';
import 'package:mc_localizer_flutter/core/skin_recipe.dart';
import 'package:mc_localizer_flutter/launcher/pixel_skin_painter.dart';

const List<String> _sources = [
  'tools/character_recipes.json',
  'tools/builtin_recipes.json',
  'tools/demo_recipes.json',
  'tools/stress_recipes.json',
];

void main() {
  test('208 个既有配方经 normalizeRenderFields 后渲染结果比对', () async {
    var total = 0;
    var identical = 0;

    // 只有这几种差异是「预期内」的，其余都算回归。
    final patternColorChanged = <String>[]; // 花纹色被自动重挑 → 会改像素
    final unexpected = <String>[];

    for (final src in _sources) {
      final raw = jsonDecode(File(src).readAsStringSync()) as List<dynamic>;
      for (final item in raw) {
        final map = ((item as Map)['recipe'] as Map).cast<String, dynamic>();
        final before = SkinRecipe.fromJson(map);
        final after = normalizeRenderFields(before);
        total++;

        final pngBefore = await paintPixelSkin(before);
        final pngAfter = await paintPixelSkin(after);

        final tag = '$src :: ${before.name}';
        if (_bytesEqual(pngBefore, pngAfter)) {
          identical++;
          continue;
        }

        // 渲染不同：判断差异是否只来自花纹色。
        // 做法：把 after 的 patternColor 换回 before 的值再渲染一次，
        // 若这样就能与 before 完全一致，则该差异确实只源于花纹色。
        final reverted = _restorePatternColors(before, after);
        final pngReverted = await paintPixelSkin(reverted);
        if (_bytesEqual(pngBefore, pngReverted)) {
          patternColorChanged.add(
              '$tag  ${_patternColorSummary(before, after)}');
        } else {
          unexpected.add(tag);
        }
      }
    }

    // ignore: avoid_print
    print('=== 配方渲染比对 ===');
    // ignore: avoid_print
    print('总计 $total，像素完全一致 $identical');
    // ignore: avoid_print
    print('仅花纹色变化 ${patternColorChanged.length}');
    for (final line in patternColorChanged.take(20)) {
      // ignore: avoid_print
      print('  · $line');
    }
    if (patternColorChanged.length > 20) {
      // ignore: avoid_print
      print('  …（省略 ${patternColorChanged.length - 20} 条）');
    }
    // ignore: avoid_print
    print('非预期变化 ${unexpected.length}');
    for (final line in unexpected) {
      // ignore: avoid_print
      print('  ! $line');
    }

    expect(unexpected, isEmpty, reason: '存在非花纹色引起的外观回归');
  }, timeout: const Timeout(Duration(minutes: 10)));
}

bool _bytesEqual(List<int> a, List<int> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

/// 把 [after] 花纹色恢复成 [before] 的值，其余保持 [after]。
SkinRecipe _restorePatternColors(SkinRecipe before, SkinRecipe after) {
  final json = after.toJson();
  final bj = before.toJson();
  for (final part in ['body', 'arms', 'legs']) {
    final map = json[part] as Map<String, dynamic>;
    final bmap = bj[part] as Map<String, dynamic>;
    map['patternColor'] = bmap['patternColor'];
  }
  return SkinRecipe.fromJson(json);
}

String _patternColorSummary(SkinRecipe before, SkinRecipe after) {
  final bits = <String>[];
  for (final part in ['body', 'arms', 'legs']) {
    final bp = _beforeOf(before, part);
    final ap = _afterOf(after, part);
    if (bp.$1 == 'none') continue;
    if (bp.$2 != ap.$2) bits.add('$part ${bp.$2}→${ap.$2}');
  }
  return bits.isEmpty ? '(无颜色名变化)' : bits.join(', ');
}

/// (pattern, patternColor)
(String, String) _beforeOf(SkinRecipe r, String part) {
  switch (part) {
    case 'body':
      return (r.body.pattern, r.body.patternColor);
    case 'arms':
      return (r.arms.pattern, r.arms.patternColor);
    default:
      return (r.legs.pattern, r.legs.patternColor);
  }
}

(String, String) _afterOf(SkinRecipe r, String part) => _beforeOf(r, part);
