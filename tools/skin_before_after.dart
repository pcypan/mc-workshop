// 改动前后并排对比图：同一批角色，左=旧配方、右=新配方。
//
// 用法（在项目根目录执行）：
//   git show HEAD:tools/character_recipes.json > .before_recipes.json
//   flutter test tools/skin_before_after.dart
//
// 输出：build/before_after.png
//
// 为什么要专门一个脚本：改配方结构之后，人眼最难判断的就是「到底变没变」。
// 把同一角色的两个版本并排放，躯干图案、肩甲、内裤色块的差异一眼可见，
// 比任何统计数字都直观。
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/skin_recipe.dart';
import 'package:mc_localizer_flutter/launcher/pixel_skin_painter.dart';

const int _zoom = 5;
const int _cols = 6; // 每行 6 个角色
const int _rows = 5; // 共 30 个角色对比

/// 从 64×64 皮肤里裁「正面」并放大贴到 dst。
/// 正面躯干 UV 是 (20,20,8,12)，头部是 (8,8,8,8)。
void _paintFront(Uint8List src, int sw, int sh, Uint8List dst, int dw, int dh,
    int dx, int dy) {
  // 头部 + 躯干 + 手臂 + 腿，拼出一个「正面人形」大致轮廓
  const regions = <List<int>>[
    [8, 8, 8, 8], // 头
    [20, 20, 8, 12], // 躯干
    [44, 20, 4, 12], // 右臂
    [36, 52, 4, 12], // 左臂
    [4, 20, 4, 12], // 右腿
    [20, 52, 4, 12], // 左腿
  ];
  // 目标布局（以 1x 像素为单位，后面统一乘 zoom）
  const layout = <List<int>>[
    [4, 0], // 头 x,y
    [4, 8], // 躯干
    [0, 8], // 右臂
    [12, 8], // 左臂
    [4, 20], // 右腿
    [8, 20], // 左腿
  ];

  for (var r = 0; r < regions.length; r++) {
    final sx = regions[r][0], sy = regions[r][1];
    final rw = regions[r][2], rh = regions[r][3];
    final ox = layout[r][0] * _zoom;
    final oy = layout[r][1] * _zoom;
    for (var y = 0; y < rh * _zoom; y++) {
      for (var x = 0; x < rw * _zoom; x++) {
        final px = sx + x ~/ _zoom;
        final py = sy + y ~/ _zoom;
        if (px >= sw || py >= sh) continue;
        final si = (py * sw + px) * 4;
        final a = src[si + 3];
        if (a == 0) continue;
        final tx = dx + ox + x;
        final ty = dy + oy + y;
        if (tx < 0 || ty < 0 || tx >= dw || ty >= dh) continue;
        final di = (ty * dw + tx) * 4;
        dst[di] = src[si];
        dst[di + 1] = src[si + 1];
        dst[di + 2] = src[si + 2];
        dst[di + 3] = a;
      }
    }
  }
}

Future<Uint8List> _render(Map recipeMap) async {
  final recipe = parseRecipeResponse(jsonEncode(recipeMap));
  return paintPixelSkin(recipe);
}

void main() {
  test('新旧配方并排对比', () async {
    final oldFile = File('.before_recipes.json');
    if (!oldFile.existsSync()) {
      // ignore: avoid_print
      print('缺少 .before_recipes.json，请先执行：\n'
          '  git show HEAD:tools/character_recipes.json > .before_recipes.json');
      return;
    }
    final oldList = jsonDecode(oldFile.readAsStringSync()) as List;
    final newList =
        jsonDecode(File('tools/character_recipes.json').readAsStringSync())
            as List;

    final newByFile = <String, Map>{};
    for (final e in newList) {
      final m = e as Map;
      newByFile[m['file'] as String] = m;
    }

    // 单元格：左右两版并排，每版 16px 宽 × 32px 高（放大 5 倍）
    const cellW = 16 * _zoom * 2 + 24; // 左旧 + 右新 + 间隔
    const cellH = 32 * _zoom + 18;
    final w = cellW * _cols;
    final h = cellH * _rows;
    final canvas = Uint8List(w * h * 4);
    for (var i = 0; i < w * h; i++) {
      canvas[i * 4] = 32;
      canvas[i * 4 + 1] = 34;
      canvas[i * 4 + 2] = 40;
      canvas[i * 4 + 3] = 255;
    }

    var shown = 0;
    for (var idx = 0; idx < oldList.length && shown < _cols * _rows; idx++) {
      final om = oldList[idx] as Map;
      final file = om['file'] as String;
      final nm = newByFile[file];
      if (nm == null) continue;

      final oldPng = await _render(om['recipe'] as Map);
      final newPng = await _render(nm['recipe'] as Map);

      Future<ui.Image> img(Uint8List b) async {
        final c = await ui.instantiateImageCodec(b);
        return (await c.getNextFrame()).image;
      }

      final oi = await img(oldPng);
      final obd = await oi.toByteData(format: ui.ImageByteFormat.rawRgba);
      final ni = await img(newPng);
      final nbd = await ni.toByteData(format: ui.ImageByteFormat.rawRgba);

      final col = shown % _cols;
      final row = shown ~/ _cols;
      final cx = col * cellW + 6;
      final cy = row * cellH + 4;

      _paintFront(obd!.buffer.asUint8List(), oi.width, oi.height, canvas, w, h,
          cx, cy);
      _paintFront(nbd!.buffer.asUint8List(), ni.width, ni.height, canvas, w, h,
          cx + 16 * _zoom + 12, cy);

      shown++;
    }

    // ignore: avoid_print
    print('对比了 $shown 个角色');

    final buffer = await ui.ImmutableBuffer.fromUint8List(canvas);
    final descriptor = ui.ImageDescriptor.raw(
      buffer,
      width: w,
      height: h,
      pixelFormat: ui.PixelFormat.rgba8888,
    );
    final codec = await descriptor.instantiateCodec();
    final image = (await codec.getNextFrame()).image;
    final png = await image.toByteData(format: ui.ImageByteFormat.png);

    Directory('build').createSync(recursive: true);
    File('build/before_after.png')
        .writeAsBytesSync(png!.buffer.asUint8List());
    // ignore: avoid_print
    print('已写入 build/before_after.png （左=改前 右=改后）');
  });
}
