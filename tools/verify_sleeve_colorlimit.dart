// 真实宽袖和服配方：显式 sleeve 会不会重排全局代表色？
//
// 背景：verify_sleeve_visual.dart 用静态 T恤配方发现——开着 colorLimit 时，
// auto vs sleeve 的差异散布全图（手臂外 656px），根因是 _limitGlobal 按整图
// 颜色频次挑代表色，四肢颜色一变就重排名次 → 全图像素吸附结果微移。
//
// 那个结论是「静态配方强行改 armStyle」得到的。本脚本改用**真实链路生成的
// 宽袖和服配方**（_lm_kimono.json，armStyle=sleeve，colorLimit=18），
// 验证生产条件下这件事是否真的发生，以及幅度多大：
//   - 两版最终调色板（代表色集合）是否不同 → 直接看「是否重排」
//   - 全图差异像素 + 手臂区内/外分布
//   - 再关掉限色比一次，隔离出纯 sleeve 挖空效果
//
// 不调 API，纯本地渲染。
//
// 用法：flutter test tools/verify_sleeve_colorlimit.dart
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/recipe_generator.dart';
import 'package:mc_localizer_flutter/core/skin_recipe.dart';
import 'package:mc_localizer_flutter/launcher/pixel_skin_painter.dart';

const String _recipePath = 'D:/MCWorkshop/_lm_kimono.json';
const String _outDir = 'D:/MCWorkshop';

SkinRecipe _build({required String armStyle, required int colorLimit}) {
  final raw =
      jsonDecode(File(_recipePath).readAsStringSync()) as Map<String, dynamic>;
  final outer = Map<String, dynamic>.from(raw['outer'] as Map);
  outer['armStyle'] = armStyle;
  outer['legStyle'] = 'auto'; // 只动手臂，腿不干扰归因
  raw['outer'] = outer;
  raw['colorLimit'] = colorLimit;
  return normalizeRenderFields(SkinRecipe.fromJson(raw));
}

Future<Uint8List> rgba(Uint8List png) async {
  final codec = await ui.instantiateImageCodec(png);
  final frame = await codec.getNextFrame();
  final data = await frame.image.toByteData(format: ui.ImageByteFormat.rawRgba);
  frame.image.dispose();
  return data!.buffer.asUint8List();
}

/// 从渲染结果统计实际用到的颜色集合（不透明像素的 RGB）。
Set<int> usedColors(Uint8List px) {
  final s = <int>{};
  for (var i = 0; i < px.length; i += 4) {
    if (px[i + 3] < 200) continue;
    s.add((px[i] << 16) | (px[i + 1] << 8) | px[i + 2]);
  }
  return s;
}

String hex(int v) => '#${v.toRadixString(16).padLeft(6, '0').toUpperCase()}';

void main() {
  test('真实 kimono 配方：sleeve 是否重排代表色', () async {
    // —— 生产条件：colorLimit=18 ——
    final auto18 = await rgba(await paintPixelSkin(
        _build(armStyle: 'auto', colorLimit: 18)));
    final sleeve18 = await rgba(await paintPixelSkin(
        _build(armStyle: 'sleeve', colorLimit: 18)));

    final csAuto = usedColors(auto18);
    final csSleeve = usedColors(sleeve18);
    final onlyAuto = csAuto.difference(csSleeve);
    final onlySleeve = csSleeve.difference(csAuto);
    final common = csAuto.intersection(csSleeve);

    // ignore: avoid_print
    print('\n=== 生产 colorLimit=18 ===');
    // ignore: avoid_print
    print('auto 色数 ${csAuto.length}，sleeve 色数 ${csSleeve.length}，'
        '共有 ${common.length}');
    // ignore: avoid_print
    print('只在 auto: ${onlyAuto.map(hex).join(' ')}');
    // ignore: avoid_print
    print('只在 sleeve: ${onlySleeve.map(hex).join(' ')}');

    final repDiff = onlyAuto.isNotEmpty || onlySleeve.isNotEmpty;
    // ignore: avoid_print
    print('→ 代表色${repDiff ? '发生了重排（两版调色板不同）' : '未重排（调色板一致）'}');

    // 全图差异 + 手臂区内外
    bool inArm(int x, int y) =>
        (x >= 40 && x <= 55 && y >= 32 && y <= 47) ||
        (x >= 48 && x <= 63 && y >= 48 && y <= 63);
    var diff = 0, inArmN = 0, outArmN = 0;
    for (var y = 0; y < 64; y++) {
      for (var x = 0; x < 64; x++) {
        final i = (y * 64 + x) * 4;
        if (auto18[i] != sleeve18[i] ||
            auto18[i + 1] != sleeve18[i + 1] ||
            auto18[i + 2] != sleeve18[i + 2] ||
            auto18[i + 3] != sleeve18[i + 3]) {
          diff++;
          if (inArm(x, y)) {
            inArmN++;
          } else {
            outArmN++;
          }
        }
      }
    }
    // ignore: avoid_print
    print('全图差异 $diff px：手臂内 $inArmN，手臂外 $outArmN');

    // —— 对照：关掉限色 colorLimit=0 ——
    final auto0 = await rgba(await paintPixelSkin(
        _build(armStyle: 'auto', colorLimit: 0)));
    final sleeve0 = await rgba(await paintPixelSkin(
        _build(armStyle: 'sleeve', colorLimit: 0)));
    var diff0 = 0, inArm0 = 0, outArm0 = 0;
    for (var y = 0; y < 64; y++) {
      for (var x = 0; x < 64; x++) {
        final i = (y * 64 + x) * 4;
        if (auto0[i] != sleeve0[i] ||
            auto0[i + 1] != sleeve0[i + 1] ||
            auto0[i + 2] != sleeve0[i + 2] ||
            auto0[i + 3] != sleeve0[i + 3]) {
          diff0++;
          if (inArm(x, y)) {
            inArm0++;
          } else {
            outArm0++;
          }
        }
      }
    }
    // ignore: avoid_print
    print('\n=== 对照 colorLimit=0 ===');
    // ignore: avoid_print
    print('全图差异 $diff0 px：手臂内 $inArm0，手臂外 $outArm0');

    File('$_outDir/_sleeve_kimono_auto.png')
        .writeAsBytesSync(await paintPixelSkin(_build(armStyle: 'auto', colorLimit: 18)));
    File('$_outDir/_sleeve_kimono_explicit.png')
        .writeAsBytesSync(await paintPixelSkin(_build(armStyle: 'sleeve', colorLimit: 18)));
  }, timeout: const Timeout(Duration(minutes: 2)));
}
