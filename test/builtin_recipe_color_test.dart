import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/skin_recipe.dart';

/// 内置配方里所有色键引用都必须能解析到真实颜色。
///
/// 回归：`acc` / `acc2` 这种简写不在调色板里，`color()` 回退到中性灰
/// (#969CA6)，导致 14 张披风里 9 张发灰、玩家以为披风没图案。
/// 配方是唯一数据源，这里在 CI 层挡住无效色键。
void main() {
  test('两份内置配方无无效色键（acc/acc2 等简写）', () {
    final validNames = <String>{
      ...kDefaultPalette.keys,
      'none',
    };
    final colorFields = <String>{
      'base', 'dark', 'light', 'accent', 'accent2', 'eye', 'glow', 'trim',
      'skin', 'patternColor', 'hair', 'cloth', 'hatTrim',
    };
    final problems = <String>[];
    for (final path in [
      'tools/builtin_recipes.json',
      'tools/demo_recipes.json',
    ]) {
      final list = jsonDecode(File(path).readAsStringSync()) as List;
      for (final item in list) {
        final m = item as Map;
        final recipe = m['recipe'] as Map?;
        if (recipe == null) continue;
        final palette = recipe['palette'] as Map? ?? const {};
        final allowed = <String>{...validNames, ...palette.keys};
        for (final entry in recipe.entries) {
          if (entry.value is! Map) continue;
          final part = entry.value as Map;
          for (final field in colorFields) {
            final v = part[field];
            if (v is! String) continue;
            if (v.startsWith('#')) continue; // hex 直写
            if (v.isEmpty || allowed.contains(v)) continue;
            problems.add('${m['file']}: ${entry.key}.$field=$v');
          }
        }
      }
    }
    expect(
      problems,
      isEmpty,
      reason: '发现无效色键（会回退成灰色）：${problems.take(10).join(', ')}',
    );
  });

  test('启用披风的配方必须有可辨识徽记（不能是无图案素披风）', () {
    final plain = <String>[];
    for (final path in [
      'tools/builtin_recipes.json',
      'tools/demo_recipes.json',
    ]) {
      final list = jsonDecode(File(path).readAsStringSync()) as List;
      for (final item in list) {
        final m = item as Map;
        final recipe = m['recipe'] as Map?;
        if (recipe == null) continue;
        final cape = recipe['cape'] as Map?;
        if (cape == null || cape['enabled'] != true) continue;
        final style = cape['style'];
        final emblem = cape['emblem'];
        // border 样式只画边条、无中央图案，游戏里像没加载；emblem 样式
        // 才会在 outside 面画徽记。emblem 色也不能是 none/空。
        if (style != 'emblem' ||
            emblem == null ||
            emblem is! String ||
            emblem.isEmpty ||
            emblem == 'none') {
          plain.add('${m['file']}: style=$style emblem=$emblem');
        }
      }
    }
    expect(
      plain,
      isEmpty,
      reason: '发现无徽记的素披风（进游戏像没加载）：${plain.join(', ')}',
    );
  });
}
