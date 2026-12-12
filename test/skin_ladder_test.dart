// 第 4 项（ladder / cuffStyle 合并推导）的行为守卫。
//
// 守四件事：
// 1. 四级明度阶梯能从配方派生出来，且亮度口径与 skin_baseline.py 一致；
// 2. `body.base` / `arms.base` 被归一化合并成同一色时，那一段不算「台阶」，
//    否则每条配方的 minStep 恒为 0，指标作废；
// 3. `cuffStyle` 按有效袖长推导：短袖 → none，有袖口色 → band，frill 保留；
// 4. `cuffStyle = none` 在绘制侧真的不画袖口（旧版只特判 frill，none 会画出实带）。
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/recipe_generator.dart';
import 'package:mc_localizer_flutter/core/skin_ladder.dart';
import 'package:mc_localizer_flutter/core/skin_recipe.dart';
import 'package:mc_localizer_flutter/launcher/pixel_skin_painter.dart';

SkinRecipe build({
  Map<String, dynamic> palette = const {},
  Map<String, dynamic> outer = const {},
  Map<String, dynamic> head = const {},
  Map<String, dynamic> body = const {},
  Map<String, dynamic> arms = const {},
  Map<String, dynamic> legs = const {},
}) =>
    SkinRecipe.fromJson({
      'palette': palette,
      'head': head,
      'body': body,
      'arms': arms,
      'legs': legs,
      'outer': outer,
    });

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('四级阶梯按 head>body>limbs>boots 派生且亮度单调', () {
    final r = build(
      palette: {
        'base': '#F0F0F0', // head
        'cloth': '#B0B0B0', // body / arms
        'boot': '#404040', // boots
      },
      head: {'base': 'base'},
      body: {'base': 'cloth'},
      arms: {'base': 'cloth'},
      legs: {'base': 'cloth', 'boot': 'boot'},
    );
    final rep = deriveLadder(r);

    expect(rep.steps.map((s) => s.level).toList(),
        ['head', 'body', 'limbs', 'boots']);
    expect(rep.steps[0].luminance, greaterThan(rep.steps[1].luminance));
    expect(rep.steps[1].luminance, closeTo(rep.steps[2].luminance, 1e-9));
    expect(rep.steps[2].luminance, greaterThan(rep.steps[3].luminance));
    expect(rep.unresolvedCount, 0);
    expect(rep.verdict, '正常');
  });

  test('躯干与四肢同色时，那一段不算台阶', () {
    // 默认配方 head.base / body.base / arms.base 都是 'base'，归一化后必然同色。
    final r = normalizeRenderFields(build());
    expect(r.body.base, r.arms.base);
    final rep = deriveLadder(r);
    expect(rep.mergedPairs[1], isTrue, reason: 'body 与 limbs 引用了同一个色名');
    // mergedPairs[0] 也可能为真（head 与 body 同为 base），此时只剩 head→boots
    // 一段自由台阶——这正是「阶梯退化」的样本，不是 bug。
    expect(rep.freeStepCount,
        lessThanOrEqualTo(2),
        reason: '四级里不可能有三段自由台阶');
    expect(rep.verdict, isNot('正常'));
  });

  test('cuffStyle 由袖长与袖口色推导', () {
    // 1) 没有袖口色 → none
    expect(
        normalizeRenderFields(build(outer: {'cuffs': 'none'}))
            .outer
            .cuffStyle,
        'none');
    // 2) 有袖口色、长袖 → band
    expect(
        normalizeRenderFields(build(outer: {'cuffs': 'glow'}))
            .outer
            .cuffStyle,
        'band');
    // 3) 短袖 → none（短袖上没有可收的袖口，否则是一圈悬空带）
    expect(
        normalizeRenderFields(
                build(outer: {'cuffs': 'glow', 'armStyle': 'short'}))
            .outer
            .cuffStyle,
        'none');
    // 4) 模型真的给了 frill 就保留
    expect(
        normalizeRenderFields(
                build(outer: {'cuffs': 'glow', 'cuffStyle': 'frill'}))
            .outer
            .cuffStyle,
        'frill');
  });

  test('cuffStyle=none 在绘制侧真的不画袖口', () async {
    Future<int> cuffPixels(String style) async {
      final r = normalizeRenderFields(build(
        palette: {'cloth': '#303030', 'glow': '#FF00FF'},
        outer: {
          'cuffs': 'glow',
          'cuffStyle': style,
          'jacket': 'cloth',
          'sleeves': 'cloth',
          'pants': 'cloth',
          'garmentStyle': 'full',
        },
      ));
      // 归一化按袖长会把 none 推回 none、band 推回 band，这里直接断言风格没被改写。
      expect(r.outer.cuffStyle, style);
      final png = await paintPixelSkin(r, bakeStrength: 0, bakeAo: 0);
      final codec = await ui.instantiateImageCodec(png);
      final frame = await codec.getNextFrame();
      final data =
          await frame.image.toByteData(format: ui.ImageByteFormat.rawRgba);
      final px = data!.buffer.asUint8List();
      var n = 0;
      // 认「洋红系」而不是精确 #FF00FF：整图明度缩放（kSkinGlobalShade）会把
      // 所有像素同比例压暗，精确值会变成 #F500F5 之类，断言精确值会误报。
      for (var i = 0; i < px.length; i += 4) {
        if (px[i] > 180 && px[i + 1] < 60 && px[i + 2] > 180) n++;
      }
      return n;
    }

    final band = await cuffPixels('band');
    final none = await cuffPixels('none');
    expect(band, greaterThan(0), reason: 'band 应当画出袖口');
    expect(none, 0, reason: 'cuffStyle=none 不应再画出任何袖口像素');
  });
}
