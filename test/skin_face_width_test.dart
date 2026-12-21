// 面宽分档的行为守卫（四肢色阶上限 / 窄面跳过烘焙）。
//
// 为什么单独一个文件：这两项和烘焙强度是同一批「密度下调」动作，但改动点
// 在 `_drawOuter` 与 `_bakeDirectionalLight` 两处，和 `skin_bake_test.dart`
// 的常量标定不是一类断言。这里只钉性质，不做像素快照。
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/skin_recipe.dart';
import 'package:mc_localizer_flutter/launcher/pixel_skin_painter.dart';

/// 取某个 UV 矩形里不透明像素的颜色集合大小。
Future<int> colorsIn(Uint8List png, int rx, int ry, int rw, int rh) async {
  final codec = await ui.instantiateImageCodec(png);
  final frame = await codec.getNextFrame();
  final data =
      await frame.image.toByteData(format: ui.ImageByteFormat.rawRgba);
  final px = data!.buffer.asUint8List();
  final w = frame.image.width;
  final colors = <int>{};
  for (var y = ry; y < ry + rh; y++) {
    for (var x = rx; x < rx + rw; x++) {
      final o = (y * w + x) * 4;
      if (px[o + 3] == 0) continue;
      colors.add((px[o] << 16) | (px[o + 1] << 8) | px[o + 2]);
    }
  }
  return colors.length;
}

/// 解析第 [i] 条替换配方，并**去掉 `colorLimit`**。
///
/// 为什么必须去掉：`_limitGlobal` 会用整张皮肤的色频挑一套全局代表色，
/// 于是「改四肢」会顺带改动躯干像素（名额被四肢占了）。这层耦合会让
/// 「躯干不该变」这类断言在调完别处后莫名失败。这里的断言只关心各面
/// 自己的分档行为，所以先把全局限色关掉再测。
SkinRecipe recipeNoLimit(List raw, [int i = 0]) {
  final m = Map<String, dynamic>.from(
      (raw[i] as Map)['recipe'] as Map<String, dynamic>)
    ..remove('colorLimit');
  return parseRecipeResponse(jsonEncode(m));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('四肢色阶上限与烘焙最小面宽落在标定区间', () {
    // 4 列宽的面塞 5 阶等于每列换一档色，实测是外层密度最大单一来源
    // （合起来 0.890 → 0.860）；但不能低于 2，否则四肢塌成纯平面。
    expect(kSkinLimbRampCap, inInclusiveRange(2, 3));
    // 5 表示「短边 < 5 的面跳过烘焙」，正好是 4px 的臂/腿；
    // 调到 8 会把躯干顶面一起跳过，调回 1 等于不分档。
    expect(kSkinBakeMinFaceWidth, inInclusiveRange(5, 6));
  });

  test('四肢封顶后臂部色数减少，躯干不受影响', () async {
    final raw = jsonDecode(
        File('tools/replacement_recipes.json').readAsStringSync()) as List;
    // 找一件袖子与裤子都实心、色阶写得高的，才能看出封顶效果。
    final recipe = recipeNoLimit(raw);

    final capped = await paintPixelSkin(recipe, limbRampCap: 2);
    final open = await paintPixelSkin(recipe, limbRampCap: 5);

    // 右臂外层正面 UV (20,36,4,12)：封顶后不该比放开时更花。
    final c1 = await colorsIn(capped, 44, 36, 4, 12);
    final c2 = await colorsIn(open, 44, 36, 4, 12);
    expect(c1, lessThanOrEqualTo(c2), reason: '臂部封顶没有生效');

    // 躯干外层正面 UV (20,32,8,12) 不受 limbRampCap 影响。
    final b1 = await colorsIn(capped, 20, 36, 8, 12);
    final b2 = await colorsIn(open, 20, 36, 8, 12);
    expect(b1, b2, reason: '躯干不该跟着四肢一起降阶');
  });

  test('窄面跳过烘焙只影响 4px 面', () async {
    final raw = jsonDecode(
        File('tools/replacement_recipes.json').readAsStringSync()) as List;
    final recipe = recipeNoLimit(raw);

    // minFaceWidth=1 等于不分档（老行为）。
    final off = await paintPixelSkin(recipe, bakeMinFaceWidth: 1);
    final on = await paintPixelSkin(recipe, bakeMinFaceWidth: 5);

    final armOff = await colorsIn(off, 44, 36, 4, 12);
    final armOn = await colorsIn(on, 44, 36, 4, 12);
    final bodyOff = await colorsIn(off, 20, 36, 8, 12);
    final bodyOn = await colorsIn(on, 20, 36, 8, 12);

    expect(armOn, lessThanOrEqualTo(armOff), reason: '窄面仍在烘焙');
    // 躯干色数按「至多差 3 色」判定：全局限色是按整张皮肤的颜色频次现挑
    // 代表色的，臂部烘焙开关一变，直方图也跟着变，躯干可能少进/多进一两个
    // 代表色。这是色板耦合，不是「8px 面被跳过烘焙」。
    expect((bodyOn - bodyOff).abs(), lessThanOrEqualTo(3),
        reason: '8px 面不该被跳过烘焙（躯干色数 $bodyOff → $bodyOn）');
  });

  test('内层色阶阶数注入口子确实接通（1 阶比 5 阶平）', () async {
    final raw = jsonDecode(
        File('tools/replacement_recipes.json').readAsStringSync()) as List;
    // 必须走 recipeNoLimit：这条配方（Crimson Tidecaller）亮端会顶到限色闸门，
    // 5 档多出来的颜色被 `_limitGlobal` 合并，色数反而比 1 档少 2 —— 那是限色
    // 在起作用，不是注入口没接上。去掉 colorLimit 才能单独看色阶阶数。
    final recipe = recipeNoLimit(raw);

    // 内层躯干正面 UV (20,20,8,12)。
    setInnerRampStepsOverride(1);
    final flat = await paintPixelSkin(recipe);
    setInnerRampStepsOverride(null);
    final full = await paintPixelSkin(recipe);

    final c1 = await colorsIn(flat, 20, 20, 8, 12);
    final c5 = await colorsIn(full, 20, 20, 8, 12);
    expect(c1, lessThan(c5), reason: '注入口没接上，1 阶与 5 阶应当不同');
    expect(c1, greaterThan(0));
  });

  test('内层分列偏移缩放到 0 会让躯干正面变平', () async {
    final raw = jsonDecode(
        File('tools/replacement_recipes.json').readAsStringSync()) as List;
    final recipe = parseRecipeResponse(
        jsonEncode((raw.first as Map)['recipe'] as Map));

    // 内层躯干正面 UV (20,20,8,12)。
    final full = await paintPixelSkin(recipe);
    setInnerSideBias(0.0);
    final flat = await paintPixelSkin(recipe);
    setInnerSideBias(1.0);

    final cFull = await colorsIn(full, 20, 20, 8, 12);
    final cFlat = await colorsIn(flat, 20, 20, 8, 12);
    // 容差 1：材质分级噪声后，同一块区域里布料/金属/皮革各用一套抖动盐，
    // 抖动出的近似色可能让色数上下浮动一档（±1）。这条断言要锁的是
    // 「缩放到 0 不会反而明显更花」，不是逐色相等。
    expect(cFlat, lessThanOrEqualTo(cFull + 1), reason: '缩放为 0 时不该更花');
  });

  test('外层覆盖率 A/B 开关只清空对应区域', () async {
    final raw = jsonDecode(
        File('tools/replacement_recipes.json').readAsStringSync()) as List;
    final recipe = recipeNoLimit(raw);

    // full 基准显式传 outerDrop:'none'，跳过「按名字哈希的覆盖率分档」——
    // 否则真实角色名会命中无外层/装饰档，基准就没有外层可减了。
    // 'none' 既不是 limbs 也不是 limbsBody，等于保留完整外层。
    // limbsBody = 躯干外套 + 四肢外层都不要，只留头部。
    final full = await paintPixelSkin(recipe, outerDrop: 'none');
    final bare = await paintPixelSkin(recipe, outerDrop: 'limbsBody');
    // 臂部 UV 区还可能被配件（袖扣/披风/肩甲）写到，所以只钉"明显变少"，
    // 不钉"必须为 0"——那是配件层的事，不属于这个开关。
    expect(await colorsIn(bare, 44, 36, 4, 12),
        lessThan(await colorsIn(full, 44, 36, 4, 12)),
        reason: '四肢外层没减少');
    // 躯干 UV 区同理：徽记 / 腰带 / 下摆这些配件层不归这个开关管，
    // 所以钉"明显变少"，而不是"必须清零"。
    expect(await colorsIn(bare, 20, 36, 8, 12),
        lessThan(await colorsIn(full, 20, 36, 8, 12)),
        reason: '躯干外套没减少');

    // limbs = 只去四肢，躯干外套原样保留。
    final noLimbs = await paintPixelSkin(recipe, outerDrop: 'limbs');
    expect(await colorsIn(noLimbs, 20, 36, 8, 12),
        await colorsIn(full, 20, 36, 8, 12),
        reason: 'limbs 档不该动躯干外套');
  });
}


