// 诊断 full vs short 的差异到底落在哪些 UV 块。
//
// 上一个脚本报了「四肢外 566px 也有变化」，但这可能是我划分的 UV 区不全，
// 而不是渲染器真的改错了地方。这个脚本按「六部件 × 四可见面」逐块统计差异，
// 落点块块清楚，不靠推测。
//
// 用法：flutter test tools/diagnose_limb_diff.dart
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/skin_recipe.dart';
import 'package:mc_localizer_flutter/launcher/pixel_skin_painter.dart';

const String _outDir = 'D:/MCWorkshop';

/// 与 tools/skin_visible_uv.dart 的 kVisibleSurfaces 一致：[x, y, w, h]。
const Map<String, List<List<int>>> _surfaces = {
  'head': [
    [8, 8, 8, 8], [24, 8, 8, 8], [0, 8, 8, 8], [16, 8, 8, 8],
  ],
  'body': [
    [20, 20, 8, 12], [32, 20, 8, 12], [16, 20, 4, 12], [28, 20, 4, 12],
  ],
  'rightArm': [
    [44, 20, 4, 12], [52, 20, 4, 12], [40, 20, 4, 12], [48, 20, 4, 12],
  ],
  'leftArm': [
    [36, 52, 4, 12], [44, 52, 4, 12], [32, 52, 4, 12], [40, 52, 4, 12],
  ],
  'rightLeg': [
    [4, 20, 4, 12], [12, 20, 4, 12], [0, 20, 4, 12], [8, 20, 4, 12],
  ],
  'leftLeg': [
    [20, 52, 4, 12], [28, 52, 4, 12], [16, 52, 4, 12], [24, 52, 4, 12],
  ],
};

const List<String> _faceNames = ['front', 'back', 'right', 'left'];

void main() {
  test('逐 UV 块统计 full vs short 差异', () async {
    final json =
        jsonDecode(File('$_outDir/_limb_short_tshirt.json').readAsStringSync())
            as Map<String, dynamic>;

    final shortA = await _rgba(
        File('$_outDir/_limb_short_tshirt_raw.png').readAsBytesSync());
    final longA =
        await _rgba(File('$_outDir/_limb_long_tshirt_raw.png').readAsBytesSync());

    var total = 0;
    final perBlock = <String, int>{};
    // 未归入任何已知 UV 块的差异像素（真正的「野区」）。
    var offBlock = 0;

    for (var y = 0; y < 64; y++) {
      for (var x = 0; x < 64; x++) {
        final i = (y * 64 + x) * 4;
        if (shortA[i] == longA[i] &&
            shortA[i + 1] == longA[i + 1] &&
            shortA[i + 2] == longA[i + 2]) {
          continue;
        }
        total++;
        String? found;
        for (final e in _surfaces.entries) {
          for (var f = 0; f < e.value.length; f++) {
            final r = e.value[f];
            if (x >= r[0] && x < r[0] + r[2] && y >= r[1] && y < r[1] + r[3]) {
              found = '${e.key}/${_faceNames[f]}';
              break;
            }
          }
          if (found != null) break;
        }
        if (found == null) {
          offBlock++;
        } else {
          perBlock[found] = (perBlock[found] ?? 0) + 1;
        }
      }
    }

    // ignore: avoid_print
    print('\n=== full vs short 逐块差异 ===');
    // ignore: avoid_print
    print('差异总数 $total，未归入任何 UV 块 $offBlock');
    final sorted = perBlock.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    for (final e in sorted) {
      // ignore: avoid_print
      print('  ${e.key.padRight(18)} ${e.value} px');
    }

    // —— 关键判据：差异是否只落在四肢的四可见面内 ——
    //
    // 手臂/腿各宽 4px，每面 4×12=48px，四面 192px，两臂两腿共 768px。
    // 超出这个范围的差异说明造型改动波及了别处。
    final limbBlocks = perBlock.entries
        .where((e) => e.key.startsWith('rightArm') || e.key.startsWith('leftArm') ||
            e.key.startsWith('rightLeg') || e.key.startsWith('leftLeg'))
        .fold<int>(0, (s, e) => s + e.value);
    final nonLimb = total - limbBlocks;

    // ignore: avoid_print
    print('\n四肢四可见面内 $limbBlocks px，其余 $nonLimb px');
    // ignore: avoid_print
    print('四肢四可见面总共有 ${4 * 4 * 4 * 12} px，差异占比 '
        '${(limbBlocks / (4 * 4 * 4 * 12) * 100).toStringAsFixed(1)}%');

    // 补全后重新渲染一次，确认这次差异是否稳定（渲染是确定性的）。
    final recipe = SkinRecipe.fromJson(json);
    final again = await paintPixelSkin(recipe);
    expect(again, File('$_outDir/_limb_short_tshirt_raw.png').readAsBytesSync(),
        reason: '渲染不确定？两次结果应完全一致');
  }, timeout: const Timeout(Duration(minutes: 5)));
}

Future<Uint8List> _rgba(Uint8List png) async {
  final codec = await ui.instantiateImageCodec(png);
  final frame = await codec.getNextFrame();
  final data =
      await frame.image.toByteData(format: ui.ImageByteFormat.rawRgba);
  frame.image.dispose();
  return data!.buffer.asUint8List();
}
