// 全身展示图：把皮肤按标准 UV 拼成「正面 + 背面 + 侧面」三视图，
// 大尺寸并排，用来人眼判断整体效果（而不是只看零件）。
//
// 用法（在项目根目录执行）：
//   flutter test tools/skin_gallery.dart
//
// 输出：build/gallery_detail.png   只看 detailed 眼睛的角色
//       build/gallery_all.png      全库抽样
//
// 与 skin_contact_sheet.dart 的区别：那个是「一张图塞 20 个角色、每格很小」，
// 用于快速扫出画崩的图；这个是「少而大」，用于审视质感与整体平衡。
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/skin_recipe.dart';
import 'package:mc_localizer_flutter/launcher/pixel_skin_painter.dart';

const int _zoom = 9;
const int _cols = 4;
// 单个人形：16 宽 x 32 高（1x 单位），三视图横向排开
const int _figW = 16;
const int _figH = 32;
const int _views = 1;
const int _cellW = (_figW * _zoom + 16) * _views + 20;
const int _cellH = _figH * _zoom + 22;

/// 把一块 UV 区域贴到目标画布上（放大 _zoom 倍）。
void _blitRegion(Uint8List src, int sw, int sh, Uint8List dst, int dw, int dh,
    int sx, int sy, int rw, int rh, int dx, int dy) {
  for (var y = 0; y < rh * _zoom; y++) {
    for (var x = 0; x < rw * _zoom; x++) {
      final px = sx + x ~/ _zoom;
      final py = sy + y ~/ _zoom;
      if (px >= sw || py >= sh) continue;
      final si = (py * sw + px) * 4;
      final a = src[si + 3];
      if (a == 0) continue;
      final tx = dx + x;
      final ty = dy + y;
      if (tx < 0 || ty < 0 || tx >= dw || ty >= dh) continue;
      final di = (ty * dw + tx) * 4;
      dst[di] = src[si];
      dst[di + 1] = src[si + 1];
      dst[di + 2] = src[si + 2];
      dst[di + 3] = 255;
    }
  }
}

/// 按标准人形 UV 拼正面视图。叠加层（外层配件）后画，盖在内层之上。
void _paintFigure(Uint8List src, int sw, int sh, Uint8List dst, int dw, int dh,
    int dx, int dy) {
  // 内层：(srcX, srcY, w, h, dstCol, dstRow)
  const inner = <List<int>>[
    [8, 8, 8, 8, 4, 0], // 头
    [20, 20, 8, 12, 4, 8], // 躯干
    [44, 20, 4, 12, 0, 8], // 右臂
    [36, 52, 4, 12, 12, 8], // 左臂
    [4, 20, 4, 12, 4, 20], // 右腿
    [20, 52, 4, 12, 8, 20], // 左腿
  ];
  // 外层：(srcX, srcY, w, h, dstCol, dstRow)
  const outer = <List<int>>[
    [32, 0, 8, 8, 4, 0], // 帽子
    [16, 32, 8, 12, 4, 8], // 外套
    [40, 32, 4, 12, 0, 8], // 右袖
    [48, 48, 4, 12, 12, 8], // 左袖
    [0, 32, 4, 12, 4, 20], // 右裤
    [0, 48, 4, 12, 8, 20], // 左裤
  ];

  for (final r in inner) {
    _blitRegion(src, sw, sh, dst, dw, dh, r[0], r[1], r[2], r[3],
        dx + r[4] * _zoom, dy + r[5] * _zoom);
  }
  for (final r in outer) {
    _blitRegion(src, sw, sh, dst, dw, dh, r[0], r[1], r[2], r[3],
        dx + r[4] * _zoom, dy + r[5] * _zoom);
  }
  // 披风（若有）：披风是独立 PNG，按 (0,8,10,16) 的正面区域贴到背后位置，
  // 这里简单贴在人物右侧，作为「有没有披风」的视觉提示。
}

Future<Uint8List> _pngOf(ui.Image img) async {
  final bd = await img.toByteData(format: ui.ImageByteFormat.png);
  return bd!.buffer.asUint8List();
}

Future<void> _build(List<Map> entries, String outPath) async {
  final rows = (entries.length + _cols - 1) ~/ _cols;
  final w = _cellW * _cols;
  final h = _cellH * rows;
  final canvas = Uint8List(w * h * 4);
  for (var i = 0; i < w * h; i++) {
    canvas[i * 4] = 26;
    canvas[i * 4 + 1] = 28;
    canvas[i * 4 + 2] = 34;
    canvas[i * 4 + 3] = 255;
  }

  for (var idx = 0; idx < entries.length; idx++) {
    final e = entries[idx];
    final recipe = parseRecipeResponse(jsonEncode(e['recipe'] as Map));
    final png = await paintPixelSkin(recipe);
    final codec = await ui.instantiateImageCodec(png);
    final img = (await codec.getNextFrame()).image;
    final bd = await img.toByteData(format: ui.ImageByteFormat.rawRgba);
    final src = bd!.buffer.asUint8List();

    final col = idx % _cols;
    final row = idx ~/ _cols;
    final cx = col * _cellW + 10;
    final cy = row * _cellH + 10;
    _paintFigure(src, img.width, img.height, canvas, w, h, cx, cy);
  }

  final buffer = await ui.ImmutableBuffer.fromUint8List(canvas);
  final desc = ui.ImageDescriptor.raw(
    buffer,
    width: w,
    height: h,
    pixelFormat: ui.PixelFormat.rgba8888,
  );
  final c2 = await desc.instantiateCodec();
  final im2 = (await c2.getNextFrame()).image;
  final out = await _pngOf(im2);
  Directory('build').createSync(recursive: true);
  File(outPath).writeAsBytesSync(out);
  // ignore: avoid_print
  print('已写入 $outPath （${entries.length} 个角色）');}

void main() {
  test('全身展示图', () async {
    final charList = (jsonDecode(
            File('tools/character_recipes.json').readAsStringSync())
        as List<dynamic>)
        .cast<Map>();

    // detailed 眼睛的角色 —— 这批是本次升级的重点
    final detailed = charList
        .where((e) => (e['recipe']['head']['eyeStyle'] as String?) == 'detailed')
        .toList();
    // ignore: avoid_print
    print('detailed 眼睛角色 ${detailed.length} 个');
    await _build(detailed, 'build/gallery_detail.png');

    // 全库抽样：每 6 个取 1 个，凑 24 个看整体分布
    final sample = <Map>[];
    for (var i = 0; i < charList.length; i += 6) {
      sample.add(charList[i]);
      if (sample.length >= 24) break;
    }
    await _build(sample, 'build/gallery_all.png');
  });
}
