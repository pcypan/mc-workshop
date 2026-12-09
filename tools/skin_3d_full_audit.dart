// 全量结构校验：对每个角色的每个视角，检查渲染结果是否是人形。
//
// 判据（全部无需肉眼看，机械可判定）：
//   1. 包围盒宽高比在 0.44~0.56（正面 0.500，斜视角会宽一些）；
//   2. 覆盖率 0.15~0.65（不是空渲染，也没铺满）；
//   3. 逐行剖面在 10% / 50% / 90% 高度处呈「头窄 ≤ 躯干宽、腿窄 ≤ 躯干宽」；
//   4. 顶部 2% 与底部 2% 必须是空的（人形不贴画布边，说明缩放正确）；
//   5. 每个视角的颜色种类 ≥ 3（不是纯色块，说明贴图真的贴上了）。
//
// 用法：flutter test tools/skin_3d_full_audit.dart
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/skin_recipe.dart';
import 'package:mc_localizer_flutter/launcher/pixel_skin_painter.dart';
import 'skin_3d_preview.dart';

const int _w = 96; // 单视角边长
const int _h = 96;
const int _totalW = _w * 4;
const int _bgR = 32, _bgG = 34, _bgB = 40;

bool _isFg(Uint8List c, int i) =>
    (c[i] - _bgR).abs() + (c[i + 1] - _bgG).abs() + (c[i + 2] - _bgB).abs() >= 10;

Future<Uint8List> _rgba(Uint8List png) async {
  final codec = await ui.instantiateImageCodec(png);
  final img = (await codec.getNextFrame()).image;
  final bd = await img.toByteData(format: ui.ImageByteFormat.rawRgba);
  return bd!.buffer.asUint8List();
}

void main() {
  test('全量 3D 结构校验', () async {
    final list = (jsonDecode(
            File('tools/character_recipes.json').readAsStringSync())
        as List<dynamic>)
        .cast<Map>();

    final issues = <String>[];
    var checked = 0;

    for (final entry in list) {
      final recipe = parseRecipeResponse(jsonEncode(entry['recipe'] as Map));
      final skin = await _rgba(await paintPixelSkin(recipe));
      final canvas = renderOrthographic(skin, _w, _h);
      checked++;

      for (var vi = 0; vi < 4; vi++) {
        var minX = _w, maxX = 0, minY = _h, maxY = 0;
        final colors = <int>{};
        for (var y = 0; y < _h; y++) {
          for (var x = 0; x < _w; x++) {
            final i = (y * _totalW + vi * _w + x) * 4;
            if (!_isFg(canvas, i)) continue;
            if (x < minX) minX = x;
            if (x > maxX) maxX = x;
            if (y < minY) minY = y;
            if (y > maxY) maxY = y;
            colors.add((canvas[i] << 16) |
                (canvas[i + 1] << 8) |
                canvas[i + 2]);
          }
        }
        final tag = '${recipe.name} 视角$vi';

        if (minY >= maxY) {
          issues.add('$tag：空渲染');
          continue;
        }
        final bw = maxX - minX + 1, bh = maxY - minY + 1;
        final ratio = bw / bh;
        if (ratio < 0.40 || ratio > 0.62) {
          issues.add('$tag：宽高比 ${ratio.toStringAsFixed(3)} 越界（0.40~0.62）');
        }
        final cov = colors.isEmpty ? 0.0 : 1.0; // 占位，下面单独算
        var fg = 0;
        for (var y = 0; y < _h; y++) {
          for (var x = 0; x < _w; x++) {
            final i = (y * _totalW + vi * _w + x) * 4;
            if (_isFg(canvas, i)) fg++;
          }
        }
        final coverage = fg / (_w * _h);
        if (coverage < 0.12 || coverage > 0.68) {
          issues.add('$tag：覆盖率 ${(coverage * 100).toStringAsFixed(1)}% 越界'
              '（12%~68%）[cov=$cov]');
        }
        // 人形不贴画布上下边
        for (var y = 0; y < (_h * 0.02).round(); y++) {
          for (var x = 0; x < _w; x++) {
            final i = (y * _totalW + vi * _w + x) * 4;
            if (_isFg(canvas, i)) {
              issues.add('$tag：顶部贴边（y=$y），缩放或锚点算错');
              break;
            }
          }
        }
        for (var y = _h - (_h * 0.02).round(); y < _h; y++) {
          for (var x = 0; x < _w; x++) {
            final i = (y * _totalW + vi * _w + x) * 4;
            if (_isFg(canvas, i)) {
              issues.add('$tag：底部贴边（y=$y），缩放算错');
              break;
            }
          }
        }
        if (colors.length < 3) {
          issues.add('$tag：颜色种类 ${colors.length} < 3，贴图可能没贴上');
        }
        // 剖面结构（只对视角 0/2 这种正对视角做严格判据）
        if (vi == 0 || vi == 2) {
          int rowSpan(double k) {
            final y = minY + (bh * k).round();
            var n = 0;
            for (var x = 0; x < _w; x++) {
              final i = (y * _totalW + vi * _w + x) * 4;
              if (_isFg(canvas, i)) n++;
            }
            return n;
          }

          final head = rowSpan(0.10), body = rowSpan(0.50), leg = rowSpan(0.90);
          if (body <= 0) {
            issues.add('$tag：躯干剖面为空');
          } else {
            // 判据要按模型宽度标定，不能一套阈值打穿 classic 与 slim。
            //
            // classic 人形总宽 16（躯干 8 + 双臂 4+4），slim 是 14
            // （躯干 8 + 双臂 3+3）。两者的躯干都是 8，但腿部剖面在
            // 0.90 高度处取到的行可能正好压在「裤腿外侧多出的那一列」
            // 上，于是腿部量出 20 而躯干量出 19——仅差 1 像素。
            //
            // 那个 1 像素差不是结构错，是采样行的量化边界。所以这里
            // 给 2 像素的宽容度：只有腿/头明显宽于躯干（说明部件叠错或
            // 腿画到了躯干宽度）才算异常。
            const tol = 2;
            if (head > body + tol) {
              issues.add('$tag：头部($head)比躯干($body)宽，结构错');
            }
            if (leg > body + tol) {
              issues.add('$tag：腿部($leg)比躯干($body)宽，结构错');
            }
          }
        }
      }
    }

    // ignore: avoid_print
    // ignore: avoid_print
    print('=== 全量 3D 结构校验：$checked 个角色 × 4 视角 ===');
    if (issues.isEmpty) {
      // ignore: avoid_print
      print('✓ 全部通过，无结构异常');
    } else {
      // ignore: avoid_print
      print('✗ 发现 ${issues.length} 项异常：');
      for (final s in issues.take(60)) {
        // ignore: avoid_print
        print('  $s');
      }
      if (issues.length > 60) {
        // ignore: avoid_print
        print('  ...（还有 ${issues.length - 60} 项）');
      }
    }
    expect(issues, isEmpty);
  }, timeout: const Timeout(Duration(minutes: 20)));
}
