// 重绘指定的内置皮肤子集（用于「重头重新生成 50 个」这类验证）。
//
// ## 为什么不能直接用 render_builtin_recipes.dart
//
// 那个工具用 `parseRecipeResponse` 直接画，**跳过了 `normalizeRenderFields()`**。
// 而生产链路是：
//
//     parseRecipeResponse → normalizeEnumFields → ensureInnerDetail
//       → ensurePatternFromDescription → normalizeRenderFields → paintPixelSkin
//
// 跳过后三个步骤，画出来的东西和真实用户看到的就不是一回事——
// 尤其那 26 个 `outer.trimOutline` 缺失的旧配方（jacket=none）不会被补全。
// 验证的目的就是「确认线上会产出什么」，链路必须一致，否则验了也是白验。
//
// ## 用法
//
//   flutter test tools/render_subset_50.dart
//
// 选中的 50 个由 `--subset` 侧生成（见 tools/select_subset_50.py），
// 本脚本读 `tools/_subset_50.json`（[{file, name, src}]）。

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/recipe_generator.dart';
import 'package:mc_localizer_flutter/core/skin_recipe.dart';
import 'package:mc_localizer_flutter/launcher/pixel_skin_painter.dart';

const String _subsetFile = 'tools/_subset_50.json';

void main() {
  test('按生产链路重绘指定子集', () async {
    final sel = jsonDecode(File(_subsetFile).readAsStringSync()) as List<dynamic>;

    // 把三份源文件按 file 建索引，避免重复读盘。
    final byFile = <String, Map<String, dynamic>>{};
    for (final src in [
      'tools/builtin_recipes.json',
      'tools/demo_recipes.json',
      'tools/character_recipes.json',
    ]) {
      for (final item in jsonDecode(File(src).readAsStringSync()) as List) {
        final m = (item as Map).cast<String, dynamic>();
        byFile[m['file'] as String] = m;
      }
    }

    final dir = Directory('assets/builtin_skins');
    var painted = 0;
    var capes = 0;
    var normalizedGaps = 0;
    final missing = <String>[];

    for (final raw in sel) {
      final entry = (raw as Map).cast<String, dynamic>();
      final file = entry['file'] as String;
      final srcItem = byFile[file];
      if (srcItem == null) {
        missing.add(file);
        continue;
      }
      final name = entry['name'] as String? ?? srcItem['name'] as String;
      final recipeMap = srcItem['recipe'] as Map;

      // === 与生产完全一致的链路 ===
      final parsed = normalizeEnumFields(
        ensureInnerDetail(parseRecipeResponse(jsonEncode(recipeMap))),
      );
      final beforeNorm = normalizeRenderFields(
        ensurePatternFromDescription(parsed, name),
      );
      // 记录有多少条被补全改动了（诊断用，不参与断言）。
      if (!_sameRender(beforeNorm, parsed)) normalizedGaps++;

      File('${dir.path}/$file')
          .writeAsBytesSync(await paintPixelSkin(beforeNorm));
      painted++;

      if (beforeNorm.cape.enabled) {
        final capeFile = file.replaceAll('.png', '_cape.png');
        File('${dir.path}/$capeFile')
            .writeAsBytesSync(await paintCape(beforeNorm));
        capes++;
      }
    }

    // ignore: avoid_print
    print('已按生产链路重绘 $painted 张（披风 $capes 张）'
        '，其中 $normalizedGaps 条被 normalize 补全过');
    if (missing.isNotEmpty) {
      // ignore: avoid_print
      print('⚠ 未在源文件中找到：$missing');
    }
    expect(painted, sel.length);
  }, timeout: const Timeout(Duration(minutes: 15)));
}

/// 粗略判断归一化是否改动了「会影响渲染结果」的字段。
///
/// 三个部件的类型各不相同，不能塞进同一个列表做循环，逐项列出更直白。
bool _sameRender(SkinRecipe after, SkinRecipe before) {
  if (after.shading != before.shading) return false;
  if (after.body.base != before.body.base) return false;
  if (after.arms.base != before.arms.base) return false;
  if (after.legs.base != before.legs.base) return false;
  if (after.outer.trimOutline != before.outer.trimOutline) return false;
  if (after.body.patternColor != before.body.patternColor) return false;
  if (after.arms.patternColor != before.arms.patternColor) return false;
  if (after.legs.patternColor != before.legs.patternColor) return false;
  return true;
}
