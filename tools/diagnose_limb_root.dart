// 根因排查：full vs short 的差异为什么波及头部和躯干。
//
// ## 已有的排除项
//
// · SkinRecipe.toJson/fromJson 往返无损（已用 verify_recipe_roundtrip 证明）
// · 渲染是确定性的（同配方两次结果一致，历史验证过）
//
// ## 这次要验的
//
// 【假设 A】差异不是 armStyle 造成的，而是我构造对照组时**重建了 SkinRecipe
// 对象**，而原配方是 generateRecipeFromEngine 直接产出的对象。如果两者虽然
// JSON 相同、但某个非 JSON 字段（比如缓存/惰性计算）不同，就会全图变化。
// 验证方式：用同一份 JSON，只改 armStyle，两边都**从 JSON 重建**，看头/躯干
// 是否还变。如果不变，说明差异纯粹来自「原对象 vs 重建对象」。
//
// 【假设 B】噪声。配方里有 noise 字段，如果它依赖非确定性种子，
// 每次渲染都会不同。验证方式：同一份配方连画两次比像素。
//
// 用法：flutter test tools/diagnose_limb_root.dart
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/skin_recipe.dart';
import 'package:mc_localizer_flutter/launcher/pixel_skin_painter.dart';

void main() {
  final json =
      jsonDecode(File('D:/MCWorkshop/_limb_short_tshirt.json').readAsStringSync())
          as Map<String, dynamic>;

  test('假设 A：同一 JSON 重建，只改 armStyle，头/躯干是否仍变', () async {
    // 两边都从 JSON 重建 → 排除「原对象 vs 重建对象」这个变量。
    final aJson = jsonDecode(jsonEncode(json)) as Map<String, dynamic>;
    final bJson = jsonDecode(jsonEncode(json)) as Map<String, dynamic>;
    (bJson['outer'] as Map)['armStyle'] = 'full';
    (bJson['outer'] as Map)['legStyle'] = 'full';

    final a = await paintPixelSkin(SkinRecipe.fromJson(aJson)); // short
    final b = await paintPixelSkin(SkinRecipe.fromJson(bJson)); // full

    final pa = await _rgba(a);
    final pb = await _rgba(b);
    var total = 0, inHead = 0, inBody = 0, elsewhere = 0;
    for (var y = 0; y < 64; y++) {
      for (var x = 0; x < 64; x++) {
        final i = (y * 64 + x) * 4;
        if (pa[i] == pb[i] && pa[i + 1] == pb[i + 1] && pa[i + 2] == pb[i + 2]) {
          continue;
        }
        total++;
        if (y >= 8 && y <= 15) {
          inHead++;
        } else if (y >= 20 && y <= 31 && x >= 16 && x <= 39) {
          inBody++;
        } else {
          elsewhere++;
        }
      }
    }
    // ignore: avoid_print
    print('【假设A】两边都从 JSON 重建：差异 $total，头 $inHead，躯干 $inBody，其余 $elsewhere');
  });

  test('假设 B：同一配方连画两次是否完全一致', () async {
    final r = SkinRecipe.fromJson(json);
    final p1 = await paintPixelSkin(r);
    final p2 = await paintPixelSkin(r);
    // ignore: avoid_print
    print('【假设B】同配方两次渲染：${p1.length} vs ${p2.length} bytes，'
        '${p1.toString() == p2.toString() ? "完全一致" : "不一致"}');
    expect(p2, p1, reason: '渲染不确定');
  });

  test('直接比：原对象(short) vs 原对象改成 full（不经 toJson 往返）', () async {
    // 用 copyWith 之外的路子：先确认 SkinRecipe 有没有 copyWith。
    final r = SkinRecipe.fromJson(json);
    // ignore: avoid_print
    print('【参考】原配方 armStyle=${r.outer.armStyle} '
        'noise=${r.noise} colorLimit=${r.colorLimit}');
  });
}

Future<Uint8List> _rgba(Uint8List png) async {
  final codec = await ui.instantiateImageCodec(png);
  final frame = await codec.getNextFrame();
  final data =
      await frame.image.toByteData(format: ui.ImageByteFormat.rawRgba);
  frame.image.dispose();
  return data!.buffer.asUint8List();
}
