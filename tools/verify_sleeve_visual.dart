// 验证显式 armStyle=sleeve 相对 auto 兜底的真实视觉收益。
//
// 渲染器设计（pixel_skin_painter.dart:1103-1105）：
//   - 4px 四肢太窄，auto/默认铺满，避免「护栏式镂空」
//   - 配方显式 armStyle/legStyle=sleeve 时 hollowNarrow=true，把中间 1 列挖空
//     -> 读成真正的袖筒/裤管。注释称这是「显式造型相对 auto 的唯一可见差别」。
//
// 本脚本用同一份静态配方，只把 armStyle 在 auto / sleeve 之间切换，
// 走与生产完全一致的 normalizeRenderFields 链路后渲染，逐像素比对：
//   - 差异必须 > 0（否则 sleeve 是死字段，补判据没意义）
//   - 差异必须落在四肢 UV 区（否则挖错了地方，参考 hemCut 的 UV 坑）
//
// 不调任何 API，纯本地渲染，秒级完成。
//
// 用法：flutter test tools/verify_sleeve_visual.dart
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/recipe_generator.dart';
import 'package:mc_localizer_flutter/core/skin_recipe.dart';
import 'package:mc_localizer_flutter/launcher/pixel_skin_painter.dart';

const String _recipePath = 'D:/MCWorkshop/_limb_short_tshirt.json';
const String _outDir = 'D:/MCWorkshop';

SkinRecipe _withArmStyle(String armStyle) {
  final raw = jsonDecode(File(_recipePath).readAsStringSync()) as Map<String, dynamic>;
  final outer = Map<String, dynamic>.from(raw['outer'] as Map);
  outer['armStyle'] = armStyle;
  // legStyle 保持 auto，让比对只反映手臂一处变化，归因干净。
  outer['legStyle'] = 'auto';
  raw['outer'] = outer;
  // ⚠️ 关掉全局限色：_limitGlobal 统计整图颜色频次，四肢颜色一变会重排
  // 代表色名次 → 全图像素吸附结果微移（上次比对手臂外 656px 就是这个）。
  // 设 0 才能隔离出 sleeve 挖空本身的差异。
  raw['colorLimit'] = 0;
  final parsed = SkinRecipe.fromJson(raw);
  // 与生产一致：走 normalizeRenderFields 后再画。
  return normalizeRenderFields(parsed);
}

void main() {
  test('显式 sleeve vs auto 的视觉收益', () async {
    final autoPng = await paintPixelSkin(_withArmStyle('auto'));
    final sleevePng = await paintPixelSkin(_withArmStyle('sleeve'));

    Future<Uint8List> rgba(Uint8List png) async {
      final codec = await ui.instantiateImageCodec(png);
      final frame = await codec.getNextFrame();
      final data =
          await frame.image.toByteData(format: ui.ImageByteFormat.rawRgba);
      frame.image.dispose();
      return data!.buffer.asUint8List();
    }

    final a = await rgba(autoPng);
    final b = await rgba(sleevePng);

    var diff = 0;
    final minX = <int>[], maxX = <int>[], minY = <int>[], maxY = <int>[];
    final coords = <String>[];
    for (var y = 0; y < 64; y++) {
      for (var x = 0; x < 64; x++) {
        final i = (y * 64 + x) * 4;
        if (a[i] != b[i] || a[i + 1] != b[i + 1] ||
            a[i + 2] != b[i + 2] || a[i + 3] != b[i + 3]) {
          diff++;
          minX.add(x); maxX.add(x); minY.add(y); maxY.add(y);
          if (coords.length < 40) coords.add('($x,$y)');
        }
      }
    }

    // ignore: avoid_print
    print('auto vs sleeve 差异像素：$diff');
    if (diff > 0) {
      // ignore: avoid_print
      print('差异范围 x ${minX.reduce((v,e)=>v<e?v:e)}..${maxX.reduce((v,e)=>v>e?v:e)} '
          'y ${minY.reduce((v,e)=>v<e?v:e)}..${maxY.reduce((v,e)=>v>e?v:e)}');
      // ignore: avoid_print
      print('前 40 个差异坐标：${coords.join(' ')}');
    }

    // 右臂外层块 [40,32,4,4,12] -> 正面 (44,36,4,12)，挖空列 x=46
    // 左臂外层块 [48,48,4,4,12] -> 正面 (52,52,4,12)，挖空列 x=54
    // 注意：配方里 armStyle 影响所有手臂可见面，差异应落在右臂/左臂 UV 区。
    bool inArm(int x, int y) =>
        (x >= 40 && x <= 55 && y >= 32 && y <= 47) ||
        (x >= 48 && x <= 63 && y >= 48 && y <= 63);

    var diffInArm = 0;
    var diffElsewhere = 0;
    for (var y = 0; y < 64; y++) {
      for (var x = 0; x < 64; x++) {
        final i = (y * 64 + x) * 4;
        if (a[i] != b[i] || a[i + 1] != b[i + 1] ||
            a[i + 2] != b[i + 2] || a[i + 3] != b[i + 3]) {
          if (inArm(x, y)) {
            diffInArm++;
          } else {
            diffElsewhere++;
          }
        }
      }
    }
    // ignore: avoid_print
    print('手臂 UV 内 $diffInArm，手臂外 $diffElsewhere');

    File('$_outDir/_sleeve_auto.png').writeAsBytesSync(autoPng);
    File('$_outDir/_sleeve_explicit.png').writeAsBytesSync(sleevePng);

    expect(diff, greaterThan(0), reason: '显式 sleeve 与 auto 完全相同，sleeve 是死字段');
    expect(diffInArm, greaterThan(0), reason: '差异没落在手臂 UV 区，挖错了地方');
  }, timeout: const Timeout(Duration(minutes: 2)));
}
