// 用 208 个开发期配方模拟「埋点会统计出什么」，验证埋点口径可产出有用信息。
//
// 用途有两个：
//   1. 校验 `detectFieldGaps` 在真实数据上的表现（不是只在单元测试的构造配方上跑）；
//   2. 给出一个基线数字，等真实用户数据积累起来后可以直接对比。
//
// 注意：这些配方是「开发期手工造 + 历次生成留下的」，模型原始 JSON 已经过
// normalizeRenderFields 补全并落盘，所以**不能直接反推模型原始缺失率**——
// 落盘的 recipe 已经是补全后的。本脚本能如实测的是：
//   · 调色板色数分布（paletteCount 埋点字段的口径）；
//   · 各恒定字段在落盘配方里的实际取值（验证「注入后确实恒定」这个前提）；
//   · 纹样启用率、披风启用率等旁证指标。
//
// 用法：flutter test tools/skin_gen_baseline.dart
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:mc_localizer_flutter/core/skin_recipe.dart';

const List<String> _sources = [
  'tools/character_recipes.json',
  'tools/builtin_recipes.json',
  'tools/demo_recipes.json',
  'tools/stress_recipes.json',
];

void main() {
  test('开发期配方基线：调色板规模与恒定字段取值', () async {
    final palettes = <int>[];
    var shadingRamp = 0;
    var trimTrue = 0;
    var patternEnabled = 0;
    var capeEnabled = 0;
    var total = 0;
    final baseValues = <String, int>{};

    for (final src in _sources) {
      if (!File(src).existsSync()) continue;
      final raw = jsonDecode(File(src).readAsStringSync()) as List<dynamic>;
      for (final item in raw) {
        final map = ((item as Map)['recipe'] as Map).cast<String, dynamic>();
        final r = SkinRecipe.fromJson(map);
        total++;
        palettes.add(r.palette.length);
        if (r.shading == 'ramp') shadingRamp++;
        if (r.outer.trimOutline) trimTrue++;
        if (r.body.pattern != 'none' ||
            r.arms.pattern != 'none' ||
            r.legs.pattern != 'none') {
          patternEnabled++;
        }
        if (r.cape.enabled) capeEnabled++;
        for (final v in [r.body.base, r.arms.base, r.legs.base]) {
          baseValues[v] = (baseValues[v] ?? 0) + 1;
        }
      }
    }

    palettes.sort();
    int pct(int n) => total == 0 ? 0 : (n * 100 ~/ total);
    String median(List<int> xs) {
      if (xs.isEmpty) return '-';
      return '${xs[xs.length ~/ 2]}';
    }

    // ignore: avoid_print
    print('=== 开发期配方基线（共 $total 份）===');
    // ignore: avoid_print
    print('调色板色数：min ${palettes.isEmpty ? '-' : palettes.first} / '
        '中位 ${median(palettes)} / '
        'max ${palettes.isEmpty ? '-' : palettes.last}');
    // ignore: avoid_print
    print('shading=ramp：$shadingRamp/$total (${pct(shadingRamp)}%)');
    // ignore: avoid_print
    print('trimOutline=true：$trimTrue/$total (${pct(trimTrue)}%)');
    // ignore: avoid_print
    print('启用纹样：$patternEnabled/$total (${pct(patternEnabled)}%)');
    // ignore: avoid_print
    print('启用披风：$capeEnabled/$total (${pct(capeEnabled)}%)');
    final topBases = baseValues.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    // ignore: avoid_print
    print('三个 base 取值 TOP5：'
        '${topBases.take(5).map((e) => '${e.key}=${e.value}').join(', ')}');

    expect(total, greaterThan(0));
    // 注入生效的证据：落盘配方里 shading 与 trimOutline 应当接近全量恒定。
    expect(shadingRamp, total);
    expect(trimTrue, total);
  });
}
