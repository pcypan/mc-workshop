// 明度阶梯（ladder）体检：把提示词里的「head>body>limbs>boots 四级阶梯」
// 从一句写作指令变成可测量的数字。
//
// 用法（在项目根目录执行）：
//   flutter test tools/ladder_audit.dart
//   MC_RECIPE_FILES=tools/replacement_recipes.json flutter test tools/ladder_audit.dart
//
// 为什么要有这个：`recipe_generator` 的提示词里把四级明度阶梯写成
// 「社区评分高的皮肤第一规则」，但这条规则此前没有任何校验 —— 模型给了
// 四个色名，它们是不是真的拉开了四个台阶，只有人眼能看出来。这个脚本
// 用和 `tools/skin_baseline.py` 完全一致的亮度公式（0.299/0.587/0.114）
// 把四级算出来，于是：
//   - 阶梯断裂（下一级比上一级更亮）→ 逐条列出；
//   - 台阶过浅（相邻差 < 0.04）→ 直接计数；
//   - 色名解析不到（渲染会静默变灰）→ 直接计数。
//
// 另外顺带核对 `cuffStyle` / `armStyle` / `garmentStyle` 的实际分布：
// 这三个字段决定了袖口是实带、褶边还是没有，也就是「短袖上有没有悬空袖口」。
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/recipe_generator.dart';
import 'package:mc_localizer_flutter/core/skin_ladder.dart';
import 'package:mc_localizer_flutter/core/skin_recipe.dart';

const _defaultFiles = [
  'tools/builtin_recipes.json',
  'tools/demo_recipes.json',
  'tools/character_recipes.json',
];

/// 配方文件是 `{file, name, model, category, recipe}` 的包装，
/// 真正的配方在 `recipe` 里。以前有工具直接拿外层 Map 去 `fromJson`，
/// 结果拿到的是全默认调色板——196 条算出完全相同的数字，看不出任何问题。
Map<String, dynamic> _recipeMap(Object? wrap) {
  if (wrap is Map && wrap['recipe'] is Map) {
    return Map<String, dynamic>.from(wrap['recipe'] as Map);
  }
  if (wrap is Map) return Map<String, dynamic>.from(wrap);
  return const {};
}

SkinRecipe _parse(Object? wrap) =>
    normalizeRenderFields(SkinRecipe.fromJson(_recipeMap(wrap)));

/// 归一化之后的 outer（cuffStyle 已按袖长推导）。
Map<String, dynamic>? _outerOf(Object? wrap) {
  final o = _parse(wrap).toJson()['outer'];
  return o is Map ? Map<String, dynamic>.from(o) : null;
}

void main() {
  test('四级明度阶梯体检', () async {
    final env = Platform.environment['MC_RECIPE_FILES'];
    final files = (env == null || env.trim().isEmpty)
        ? _defaultFiles
        : env.split(',').map((e) => e.trim()).where((e) => e.isNotEmpty).toList();

    final buf = StringBuffer();
    void out(String s) {
      buf.writeln(s);
      // ignore: avoid_print
      print(s);
    }

    out('${'文件'.padRight(34)}条数  单调  台阶浅  灰引用  平均最小台阶  平均总落差');
    var total = 0, totalMono = 0, totalShallow = 0, totalGray = 0;
    final shallowNames = <String>[];
    var stepSum = 0.0, spreadSum = 0.0;

    for (final f in files) {
      final raw = jsonDecode(File(f).readAsStringSync()) as List;
      var mono = 0, shallow = 0, gray = 0;
      var sSum = 0.0, spSum = 0.0;
      for (final rec in raw) {
        final r = _parse(rec);
        final rep = deriveLadder(r);
        if (rep.monotonic) mono++;
        if (rep.minStep < 0.04) {
          shallow++;
          final label = (rec is Map ? (rec['file'] ?? rec['name']) : null) ?? '?';
          shallowNames.add('$label(${rep.minStep.toStringAsFixed(3)})');
        }
        gray += rep.unresolvedCount;
        sSum += rep.minStep;
        spSum += rep.spread;
      }
      total += raw.length;
      totalMono += mono;
      totalShallow += shallow;
      totalGray += gray;
      stepSum += sSum;
      spreadSum += spSum;
      String pad(Object v, int n) => '$v'.padLeft(n);
      out('${f.padRight(34)}${pad(raw.length, 4)}${pad(mono, 6)}'
          '${pad(shallow, 8)}${pad(gray, 8)}'
          '${pad((sSum / raw.length).toStringAsFixed(3), 14)}'
          '${pad((spSum / raw.length).toStringAsFixed(3), 14)}');
    }
    out('');
    out('合计 $total 条：单调 ${(totalMono * 100 / total).toStringAsFixed(1)}%，'
        '台阶浅 $totalShallow 条，灰引用 $totalGray 级，'
        '平均最小台阶 ${(stepSum / total).toStringAsFixed(3)}，'
        '平均总落差 ${(spreadSum / total).toStringAsFixed(3)}');
    if (shallowNames.isNotEmpty) {
      out('');
      out('台阶过浅（前 15）：${shallowNames.take(15).join('、')}');
    }

    // cuffStyle / 袖长分布 —— 「短袖上有没有悬空袖口」看这里。
    out('');
    final cuffStyle = <String, int>{};
    final effArm = <String, int>{};
    final cuffNone = <String, int>{};
    for (final f in files) {
      for (final wrap in jsonDecode(File(f).readAsStringSync()) as List) {
        final o = _outerOf(wrap);
        if (o == null) continue;
        final cs = (o['cuffStyle'] ?? '(缺)').toString();
        final cuffs = (o['cuffs'] ?? '(缺)').toString();
        final arm = o['armStyle'];
        final gar = o['garmentStyle'];
        final eff = (arm is String && arm != 'auto')
            ? arm
            : (gar == 'short' ? 'short' : 'sleeve');
        cuffStyle[cs] = (cuffStyle[cs] ?? 0) + 1;
        effArm[eff] = (effArm[eff] ?? 0) + 1;
        final key = cuffs == 'none' ? 'cuffs=none' : 'cuffs=有';
        cuffNone[key] = (cuffNone[key] ?? 0) + 1;
      }
    }
    out('袖口样式（推导后）：$cuffStyle');
    out('有效袖长：$effArm');
    out('袖口色：$cuffNone');

    final outPath = Platform.environment['LADDER_OUT'];
    if (outPath != null && outPath.trim().isNotEmpty) {
      File(outPath.trim()).writeAsStringSync(buf.toString());
      // ignore: avoid_print
      print('\n已写入 $outPath');
    }
  });
}
