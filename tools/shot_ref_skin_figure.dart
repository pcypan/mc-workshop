/// 截图工具（不属于产品代码）：把参考图生成的皮肤「立起来」，升级前与升级后
/// 并排，用于人工验收渲染器升级有没有真的变好。
///
/// 为什么不直接看 64×64 的 PNG：那是**展开的 UV 图集**，脸上、背上、手臂的
/// 像素挨在一起，看起来像一堆乱码块，完全没法判断"像不像那个角色"。必须走
/// SkinFigure（正面/背面拼装 + 外层叠加）才是人眼认得的形状。
///
/// 跑法：flutter test tools\shot_ref_skin_figure.dart
/// 输出：build\skin_ref\figure_ab.png（左旧右新，按 pairs 顺序）
library;

import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/launcher/skin_service.dart' show SkinModel;
import 'package:mc_localizer_flutter/ui/skin_preview.dart';

void main() {
  const pairs = <(String, String)>[
    ('ultraman_before', 'build/skin_ref/ultraman_ref.png'),
    ('ultraman_after', 'build/skin_ref/ultraman_ref2.png'),
    ('beatrix_before', 'build/skin_ref/beatrix_ref.png'),
    ('beatrix_after', 'build/skin_ref/beatrix_ref2.png'),
  ];

  testWidgets('参考图皮肤 升级前后并排', (tester) async {
    final available =
        pairs.where((p) => File(p.$2).existsSync()).toList(growable: false);
    if (available.isEmpty) {
      // ignore: avoid_print
      print('没有可用的皮肤 PNG，跳过');
      return;
    }
    await tester.binding.setSurfaceSize(const Size(1000, 470));
    final key = GlobalKey();
    await tester.pumpWidget(
      MaterialApp(
        home: RepaintBoundary(
          key: key,
          child: Container(
            color: const Color(0xFFFFFFFF),
            padding: const EdgeInsets.all(10),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.start,
              children: [
                for (final p in available)
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 6),
                    child: SkinFigure(
                      bytes: File(p.$2).readAsBytesSync(),
                      cacheKey: p.$1,
                      model: SkinModel.classic,
                      showOuter: true,
                      width: 210,
                      height: 430,
                    ),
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
    // SkinFigure 内部 instantiateImageCodec 是真异步：fake async 下不会完成，
    // 不放进 runAsync 只会截到占位框。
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
      File('build/skin_ref/figure_ab.png')
          .writeAsBytesSync(bd!.buffer.asUint8List());
    });
    // ignore: avoid_print
    print('cols=${available.map((p) => p.$1).join(",")}');
  });
}