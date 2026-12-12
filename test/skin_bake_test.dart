// 方向光烘焙的行为守卫。
//
// 只验三件事，都是「改坏了立刻能发现」的性质，不做像素级快照：
// 1. 默认常量落在文档写明的区间里（防止手调时拍脑袋改飞）；
// 2. 开了烘焙确实会更暗（而不是被限色步骤吃掉、白做）；
// 3. 压暗幅度有上界（防止把亮色料糊成灰）。
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/skin_recipe.dart';
import 'package:mc_localizer_flutter/launcher/pixel_skin_painter.dart';

/// 解码 PNG 后按不透明像素算平均亮度（0..255）。
Future<double> meanLum(Uint8List png) async {
  final codec = await ui.instantiateImageCodec(png);
  final frame = await codec.getNextFrame();
  final data =
      await frame.image.toByteData(format: ui.ImageByteFormat.rawRgba);
  final px = data!.buffer.asUint8List();
  var sum = 0.0;
  var n = 0;
  for (var i = 0; i < px.length; i += 4) {
    if (px[i + 3] == 0) continue;
    sum += 0.299 * px[i] + 0.587 * px[i + 1] + 0.114 * px[i + 2];
    n++;
  }
  return n == 0 ? 0 : sum / n;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('烘焙常量落在标定区间', () {
    // 扫参结论：0.16 是「KL 距离改善最多、且亮色料不发灰」的一档；
    // 0.24 起白色系（银甲、白衣）下缘开始泛脏。区间收窄到 ±0.02。
    expect(kSkinBakeStrength, inInclusiveRange(0.14, 0.18));
    // AO 实测对暗像素占比没有可测贡献、只推高边缘密度，默认保持关闭。
    expect(kSkinBakeAo, inInclusiveRange(0.0, 0.02));
  });

  test('开启烘焙后整体更暗，但不会压成灰', () async {
    final raw = jsonDecode(
        File('tools/replacement_recipes.json').readAsStringSync()) as List;
    final recipe = parseRecipeResponse(
        jsonEncode((raw.first as Map)['recipe'] as Map));

    final off = await paintPixelSkin(recipe, bakeStrength: 0, bakeAo: 0);
    final on = await paintPixelSkin(recipe);

    expect(on, isNot(equals(off)), reason: '烘焙没有生效');

    final l0 = await meanLum(off);
    final l1 = await meanLum(on);
    expect(l1, lessThan(l0 - 0.5), reason: '开了烘焙却没有变暗');
    expect(l1, greaterThan(l0 - 15), reason: '压暗过度，亮色料会糊成灰');
  });
}
