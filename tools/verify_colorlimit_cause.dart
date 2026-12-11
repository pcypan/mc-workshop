// 验证「short 的差异散布到全图」是 colorLimit 全局限色造成的。
//
// ## 待证命题
//
// `_limitGlobal` 统计**整张图**的颜色频次，挑出 limit 个代表色，再把所有像素
// 吸附上去（pixel_skin_painter.dart:597-650）。所以改动四肢的颜色，
// 会改变全图颜色频次 → 代表色的挑选名次重排 → 全图每个像素的吸附结果都可能
// 微移。这不是造型改错了地方，而是限色本身是全局操作。
//
// ## 判据
//
// 把 colorLimit 设为 0（跳过限色）后重跑同一组对照：
//   - 若差异**收敛到四肢矩形内**（头/躯干 0px）→ 命题成立，差异全由限色造成
//   - 若头/躯干**仍有差异** → 命题不成立，造型改动真的波及了别处，是 bug
//
// 这条判据之所以关键：它把「造型对不对」和「限色的全局副作用」分开，
// 否则以后任何部位改动都会被误判成回归。
//
// 用法：flutter test tools/verify_colorlimit_cause.dart
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/skin_recipe.dart';
import 'package:mc_localizer_flutter/launcher/pixel_skin_painter.dart';

void main() {
  final baseJson =
      jsonDecode(File('D:/MCWorkshop/_limb_short_tshirt.json').readAsStringSync())
          as Map<String, dynamic>;

  /// 在指定 colorLimit 下比较 short vs full，返回各区域差异数。
  Future<({int total, int head, int body, int limb, int other})> compare(
      int colorLimit) async {
    Map<String, dynamic> build(String limb) {
      final j = jsonDecode(jsonEncode(baseJson)) as Map<String, dynamic>;
      j['colorLimit'] = colorLimit;
      (j['outer'] as Map)['armStyle'] = limb;
      (j['outer'] as Map)['legStyle'] = limb;
      return j;
    }

    final a = await paintPixelSkin(SkinRecipe.fromJson(build('short')));
    final b = await paintPixelSkin(SkinRecipe.fromJson(build('full')));
    final pa = await _rgba(a);
    final pb = await _rgba(b);

    var total = 0, head = 0, body = 0, limb = 0, other = 0;
    bool inLimb(int x, int y) {
      final ra = x >= 40 && x <= 55 && y >= 20 && y <= 31;
      final la = x >= 32 && x <= 47 && y >= 52 && y <= 63;
      final rl = x >= 0 && x <= 15 && y >= 20 && y <= 31;
      final ll = x >= 16 && x <= 31 && y >= 52 && y <= 63;
      return ra || la || rl || ll;
    }

    bool inHead(int y) => y >= 0 && y <= 15;
    bool inBody(int x, int y) => x >= 16 && x <= 39 && y >= 16 && y <= 31;

    for (var y = 0; y < 64; y++) {
      for (var x = 0; x < 64; x++) {
        final i = (y * 64 + x) * 4;
        if (pa[i] == pb[i] && pa[i + 1] == pb[i + 1] && pa[i + 2] == pb[i + 2]) {
          continue;
        }
        total++;
        if (inLimb(x, y)) {
          limb++;
        } else if (inHead(y)) {
          head++;
        } else if (inBody(x, y)) {
          body++;
        } else {
          other++;
        }
      }
    }
    return (total: total, head: head, body: body, limb: limb, other: other);
  }

  test('colorLimit=0（不限色）时差异是否收敛到四肢内', () async {
    final r0 = await compare(0);
    // ignore: avoid_print
    print('【colorLimit=0】 总 ${r0.total}  四肢 ${r0.limb}  头 ${r0.head}  '
        '躯干 ${r0.body}  其它 ${r0.other}');
  });

  test('colorLimit=16（原配方值）时差异分布', () async {
    final r = await compare(16);
    // ignore: avoid_print
    print('【colorLimit=16】总 ${r.total}  四肢 ${r.limb}  头 ${r.head}  '
        '躯干 ${r.body}  其它 ${r.other}');
  });

  test('colorLimit=24（放宽）时差异分布', () async {
    final r = await compare(24);
    // ignore: avoid_print
    print('【colorLimit=24】总 ${r.total}  四肢 ${r.limb}  头 ${r.head}  '
        '躯干 ${r.body}  其它 ${r.other}');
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
