// 按配方重绘全部内置原创皮肤与披风（42 张常规 + 8 张演示 + 146 张知名角色演绎，
// 披风随配方自动生成）。
//
// 用法（在项目根目录执行）：
//   flutter test tools/render_builtin_recipes.dart
//
// 配方是唯一数据源，见同目录的三份 JSON：
//   builtin_recipes.json   —— 42 张首轮四分类原创皮肤
//   demo_recipes.json      —— 8 张科幻/魔幻演示皮肤（含 5 张披风）
//   character_recipes.json —— 146 张「知名角色原创演绎」皮肤（由
//                             tools/gen_character_recipes.py 生成）
// 改完配方重跑本脚本即可覆盖 assets/builtin_skins/ 下对应的 PNG。
// 三份配方都要渲染：demo_recipes 里的披风若不跑会一直停留在旧 UV 面。
// 文件名与清单里的 file 字段一致。
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/skin_recipe.dart';
import 'package:mc_localizer_flutter/launcher/pixel_skin_painter.dart';

void main() {
  test('按配方重绘内置原创皮肤与披风', () async {
    // MC_OUT_DIR 可覆盖输出目录（扫参时避免覆盖 assets 里的成品）。
    final outDir = Platform.environment['MC_OUT_DIR'];
    final dir = Directory((outDir == null || outDir.trim().isEmpty)
        ? 'assets/builtin_skins'
        : outDir.trim());
    dir.createSync(recursive: true);

    // 方向光烘焙的两个参数，扫参时由外部注入；不设则用 painter 里的常量。
    final bakeS = double.tryParse(
        Platform.environment['SKIN_BAKE_STRENGTH'] ?? '');
    final bakeAo =
        double.tryParse(Platform.environment['SKIN_BAKE_AO'] ?? '');
    // MC_RECIPE_FILES 可覆盖默认三份配方（逗号分隔，可选前置 @ 表示只渲染前 N 条）。
    // 用途：新增批次先出少量样本看画质，确认后再全量渲染。
    //   例：MC_RECIPE_FILES=tools/replacement_recipes.json@10
    final override = Platform.environment['MC_RECIPE_FILES'];
    final files = <String>[];
    var limit = 0;
    if (override != null && override.trim().isNotEmpty) {
      for (final part in override.split(',')) {
        final p = part.trim();
        if (p.isEmpty) continue;
        final at = p.lastIndexOf('@');
        if (at > 0) {
          files.add(p.substring(0, at));
          limit = int.parse(p.substring(at + 1));
        } else {
          files.add(p);
        }
      }
    } else {
      files.addAll([
        'tools/builtin_recipes.json',
        'tools/demo_recipes.json',
        'tools/character_recipes.json',
      ]);
    }
    final recipes = <dynamic>[];
    for (final f in files) {
      recipes.addAll(jsonDecode(File(f).readAsStringSync()) as List);
    }
    final batch = limit > 0 && limit < recipes.length
        ? recipes.sublist(0, limit)
        : recipes;

    // 四肢色阶上限与烘焙最小面宽，同样可由外部注入（扫参用）。
    final limbCap = int.tryParse(
        Platform.environment['SKIN_LIMB_RAMP_CAP'] ?? '');
    final bakeMinW =
        int.tryParse(Platform.environment['SKIN_BAKE_MIN_W'] ?? '');
    // 内层色阶阶数注入：只用于拆解内层密度归因，默认不动。
    setInnerRampStepsOverride(
        int.tryParse(Platform.environment['SKIN_INNER_RAMP_STEPS'] ?? ''));
    // 内层分列明暗偏移缩放：只用于拆解结构底线，默认 null 表示不干预。
    final sideBias =
        double.tryParse(Platform.environment['SKIN_INNER_SIDE_BIAS'] ?? '');
    if (sideBias != null) setInnerSideBias(sideBias);
    // 噪声覆盖率注入：只用于 A/B，默认不动。
    final noiseCov =
        double.tryParse(Platform.environment['SKIN_NOISE_COVERAGE'] ?? '');
    if (noiseCov != null) setNoiseCoverage(noiseCov);
    // 全局限色最小色距注入：扫「色数上不去」这条线用，默认不动。
    final minDist = double.tryParse(
        Platform.environment['SKIN_MIN_COLOR_DIST'] ?? '');
    if (minDist != null) setMinColorDist(minDist);
    // 接触阴影强度注入：部件遮挡暗带的 A/B 用，默认由 painter 常量决定。
    final contact = double.tryParse(
        Platform.environment['SKIN_CONTACT_SHADOW'] ?? '');
    if (contact != null) setContactShadow(contact);
    // 整图明度缩放注入：整体压暗的 A/B 用，默认 1.0（不动）。
    final shade = double.tryParse(
        Platform.environment['SKIN_GLOBAL_SHADE'] ?? '');
    if (shade != null) setGlobalShade(shade);
    // 外层覆盖率 A/B：'' / limbs / limbsBody。
    final outerDrop = Platform.environment['SKIN_OUTER_DROP'] ?? '';
    var painted = 0;
    var capes = 0;
    // 逐层导出：MC_DEBUG_PASSES=1 时，只对第一张皮肤把每个绘制阶段单独存成
    // PNG，落到 <out>/_passes/ 下，用来定位「这条多余的线到底是哪一层写的」。
    final debugOn = (Platform.environment['MC_DEBUG_PASSES'] ?? '') == '1';
    var dumped = false;
    for (final item in batch) {
      final m = item as Map;
      final recipeMap = m['recipe'] as Map;
      final recipe = parseRecipeResponse(jsonEncode(recipeMap));
      final file = m['file'] as String;
      final wantPasses = debugOn && !dumped;
      if (wantPasses) {
        debugPasses = true;
        debugFrames.clear();
      }
      File('${dir.path}/$file').writeAsBytesSync(await paintPixelSkin(
        recipe,
        bakeStrength: bakeS ?? kSkinBakeStrength,
        bakeAo: bakeAo ?? kSkinBakeAo,
        limbRampCap: limbCap ?? kSkinLimbRampCap,
        bakeMinFaceWidth: bakeMinW ?? kSkinBakeMinFaceWidth,
        outerDrop: outerDrop,
      ));
      if (wantPasses) {
        debugPasses = false;
        dumped = true;
        final passDir = Directory('${dir.path}/_passes');
        passDir.createSync(recursive: true);
        for (final f in debugFrames) {
          File('${passDir.path}/${f.name}.png').writeAsBytesSync(await f.toPng());
        }
        // ignore: avoid_print
        print('已导出逐层快照 ${debugFrames.length} 帧 → ${passDir.path}');
      }
      painted++;

      final cape = recipeMap['cape'] as Map?;
      if (cape != null && cape['enabled'] == true) {
        final capeFile = file.replaceAll('.png', '_cape.png');
        File('${dir.path}/$capeFile').writeAsBytesSync(await paintCape(recipe));
        capes++;
      }
    }
    // 打一行汇总，方便判断是否漏渲染。
    // ignore: avoid_print
    print('已渲染皮肤 $painted 张（其中披风 $capes 张）');
  }, timeout: const Timeout(Duration(minutes: 10)));
}

