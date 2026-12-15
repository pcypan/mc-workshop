/// 截图工具（不属于产品代码）：把「参考图 → 皮肤」的成品按游戏里那样立起来，
/// 与参考照片并排出一张对照图，用于人工验收配色是否真的复现了。
///
/// 为什么不直接看 64×64 的 PNG：那是**展开的 UV 图集**，脸上、背上、手臂的
/// 像素挨在一起，看起来像一堆乱码块，完全没法判断"像不像那个角色"。必须走
/// SkinFigure（正面/背面拼装 + 外层叠加）才是人眼认得的形状。
///
/// 跑法：flutter test tools\shot_ref_skin_figure.dart
/// 输出：build\skin_ref\figure_<名字>.png
library;

import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/skin_recipe.dart';
import 'package:mc_localizer_flutter/launcher/skin_service.dart' show SkinModel;
import 'package:mc_localizer_flutter/ui/skin_preview.dart';

void main() {
  final jobs = <(String, String, String)>[
    (
      'ultraman',
      'build/skin_ref/ultraman_refined.json',
      'build/skin_ref/ultraman_ref.png',
    ),
    ('beatrix', 'build/skin_ref/beatrix_ref.json', 'build/skin_ref/beatrix_ref.png'),
  ];

  for (final job in jobs) {
    final name = job.$1;
    testWidgets('立起来看：$name', (tester) async {
      if (!File(job.$3).existsSync()) {
        // ignore: avoid_print
        print('跳过 $name：没有 ${job.$3}');
        return;
      }
      final recipe = SkinRecipe.fromJson(
        jsonDecode(File(job.$2).readAsStringSync()) as Map<String, dynamic>,
      );
      await tester.binding.setSurfaceSize(const Size(560, 640));
      final key = GlobalKey();
      await tester.pumpWidget(
        MaterialApp(
          home: RepaintBoundary(
            key: key,
            child: Container(
              color: const Color(0xFFFFFFFF),
              padding: const EdgeInsets.all(8),
              child: Row(
                children: [
                  // 正面、背面各一：背面能看出发型与外套后背是否也上了色。
                  for (final back in [false, true])
                    SkinFigure(
                      bytes: File(job.$3).readAsBytesSync(),
                      cacheKey: '${name}_$back',
                      model: SkinModel.classic,
                      back: back,
                      showOuter: true,
                      width: 240,
                      height: 480,
                    ),
                ],
              ),
            ),
          ),
        ),
      );
      for (var i = 0; i < 8; i++) {
        await tester.pump(const Duration(milliseconds: 120));
      }
      // SkinFigure 内部要 instantiateImageCodec 解码 PNG，这是真异步 IO：
      // fake async 下永远不会完成，不放进 runAsync 只会截到占位框。
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 600));
      });
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 120));
      }
      await tester.runAsync(() async {
        final boundary =
            key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
        final img = await boundary.toImage(pixelRatio: 2.0);
        final bd = await img.toByteData(format: ui.ImageByteFormat.png);
        Directory('build/skin_ref').createSync(recursive: true);
        File('build/skin_ref/figure_$name.png')
            .writeAsBytesSync(bd!.buffer.asUint8List());
      });
      // ignore: avoid_print
      print('$name: palette=${jsonEncode(recipe.palette)} '
          'jacket=${recipe.outer.jacket} sleeves=${recipe.outer.sleeves} '
          'style=${recipe.outer.garmentStyle}');
    });
  }
}