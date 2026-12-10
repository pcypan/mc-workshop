// 生成皮肤联系表：把多张 64×64 皮肤按网格放大拼成一张大图，
// 同时画出正/背/侧三视图近似，方便一眼扫出画崩的图。
//
// 用法（在项目根目录执行）：
//   flutter test tools/skin_contact_sheet.dart
//
// 输出：build/skin_contact_sheet/NN.png（每张 5×4 = 20 款皮肤）
// 单张皮肤按 4 倍放大，格内画正面 + 背面两个视角。
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';

const int _zoom = 4; // 每像素放大倍数
const int _cols = 5;
const int _rows = 4;
const int _cellW = 64 * _zoom * 2 + 16; // 正面 + 背面并排
const int _cellH = 64 * _zoom * 2 + 24; // 皮肤 64 高 → 放大后占上半，下半留空

/// 从 64×64 皮肤里裁一个面并放大到 [dst]。
/// UV 布局：头正面 (8,8,8,8) / 身正面 (20,20,8,12) / 右臂 (44,20,4,12) / …
/// 这里只做「正面 + 背面 + 头部特写」，够判断配色与层次。
void _blitFace(Uint8List src, int sw, int sh, Uint8List dst, int dw, int dh,
    int sx, int sy, int sw0, int sh0, int dx, int dy, int zoom) {
  for (var y = 0; y < sh0 * zoom; y++) {
    for (var x = 0; x < sw0 * zoom; x++) {
      final px = sx + x ~/ zoom;
      final py = sy + y ~/ zoom;
      if (px >= sw || py >= sh) continue;
      final si = (py * sw + px) * 4;
      final a = src[si + 3];
      if (a == 0) continue;
      final di = ((dy + y) * dw + (dx + x)) * 4;
      if (di < 0 || di + 3 >= dst.length) continue;
      dst[di] = src[si];
      dst[di + 1] = src[si + 1];
      dst[di + 2] = src[si + 2];
      dst[di + 3] = a;
    }
  }
}

Future<void> _drawSheet(List<String> paths, String outPath) async {
  final w = _cellW * _cols;
  final h = _cellH * _rows;
  final canvas = Uint8List(w * h * 4);
  // 深灰底，便于看清透明与浅色边缘
  for (var i = 0; i < w * h; i++) {
    canvas[i * 4] = 40;
    canvas[i * 4 + 1] = 42;
    canvas[i * 4 + 2] = 48;
    canvas[i * 4 + 3] = 255;
  }

  for (var idx = 0; idx < paths.length && idx < _cols * _rows; idx++) {
    final bytes = File(paths[idx]).readAsBytesSync();
    final codec = await ui.instantiateImageCodec(bytes);
    final img = (await codec.getNextFrame()).image;
    final data = await img.toByteData(format: ui.ImageByteFormat.rawRgba);
    final src = data!.buffer.asUint8List();
    final sw = img.width, sh = img.height;

    final cx = (idx % _cols) * _cellW;
    final cy = (idx ~/ _cols) * _cellH;
    // 正面：头(8,8) 身(20,20) 右臂(44,20) 左腿(4,20) —— 拼成一个人
    final ox = cx + 8;
    final oy = cy + 8;
    // 头正面 8×8
    _blitFace(src, sw, sh, canvas, w, h, 8, 8, 8, 8, ox + 12, oy, _zoom);
    // 身正面 8×12
    _blitFace(src, sw, sh, canvas, w, h, 20, 20, 8, 12, ox + 12, oy + 8 * _zoom, _zoom);
    // 右臂正面 4×12
    _blitFace(src, sw, sh, canvas, w, h, 44, 20, 4, 12, ox + 8 * _zoom, oy + 8 * _zoom, _zoom);
    // 左臂正面 4×12（UV 在 36,52）
    _blitFace(src, sw, sh, canvas, w, h, 36, 52, 4, 12, ox, oy + 8 * _zoom, _zoom);
    // 右腿正面 4×12（4,20）
    _blitFace(src, sw, sh, canvas, w, h, 4, 20, 4, 12, ox + 12, oy + 20 * _zoom, _zoom);
    // 左腿正面 4×12（20,52）
    _blitFace(src, sw, sh, canvas, w, h, 20, 52, 4, 12, ox + 16 * _zoom, oy + 20 * _zoom, _zoom);

    // 背面一组放在右侧
    final bx = cx + _cellW ~/ 2 + 8;
    _blitFace(src, sw, sh, canvas, w, h, 24, 8, 8, 8, bx + 12, oy, _zoom);
    _blitFace(src, sw, sh, canvas, w, h, 32, 20, 8, 12, bx + 12, oy + 8 * _zoom, _zoom);
    _blitFace(src, sw, sh, canvas, w, h, 52, 20, 4, 12, bx + 8 * _zoom, oy + 8 * _zoom, _zoom);
    _blitFace(src, sw, sh, canvas, w, h, 44, 52, 4, 12, bx, oy + 8 * _zoom, _zoom);
    _blitFace(src, sw, sh, canvas, w, h, 12, 20, 4, 12, bx + 12, oy + 20 * _zoom, _zoom);
    _blitFace(src, sw, sh, canvas, w, h, 28, 52, 4, 12, bx + 16 * _zoom, oy + 20 * _zoom, _zoom);
  }

  // 编码 PNG
  final completer = _C();
  ui.decodeImageFromPixels(canvas, w, h, ui.PixelFormat.rgba8888, (img) {
    img.toByteData(format: ui.ImageByteFormat.png).then((bd) {
      completer.value = bd!.buffer.asUint8List();
    });
  });
  while (completer.value == null) {
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
  File(outPath)
    ..createSync(recursive: true)
    ..writeAsBytesSync(completer.value!);
}

class _C {
  Uint8List? value;
}

void main() {
  test('生成皮肤联系表', () async {
    // 按 manifest.json 的顺序排，而不是按文件名字母序。
    //
    // 原因：manifest 是按分类分组的（animation-classics / casual-and-cozy / …），
    // 字母序会把同一风格的角色打散到不同页，看的时候毫无节奏。而且只有按
    // manifest 排，才能把 `name` 正确标到每一格上——字母序根本对不上号。
    final manifest = (jsonDecode(
            File('assets/builtin_skins/manifest.json').readAsStringSync())
        as List<dynamic>)
        .cast<Map>();
    final files = <String>[];
    final names = <String>[];
    for (final m in manifest) {
      final f = m['file'].toString();
      final p = 'assets/builtin_skins/$f';
      if (File(p).existsSync()) {
        files.add(p);
        names.add(m['name'].toString());
      }
    }

    final outDir = 'build/skin_contact_sheet';
    // 清掉旧页，避免上次页数更多时留下对不上的残页
    final od = Directory(outDir);
    if (od.existsSync()) {
      for (final f in od.listSync().whereType<File>()) {
        if (f.path.endsWith('.png')) f.deleteSync();
      }
    }
    final pages = (files.length / (_cols * _rows)).ceil();
    for (var p = 0; p < pages; p++) {
      final slice = files.skip(p * _cols * _rows).take(_cols * _rows).toList();
      await _drawSheet(slice, '$outDir/${(p + 1).toString().padLeft(2, "0")}.png');
    }
    // 格子索引映射：图集里第 p 页第 i 格对应哪个角色。
    // 页面侧靠它给每格标名字（在 PNG 上烧字要额外塞点阵字体，收益不划算）。
    File('$outDir/cells.json').writeAsStringSync(jsonEncode([
      for (var i = 0; i < files.length; i++)
        {
          'page': i ~/ (_cols * _rows),
          'slot': i % (_cols * _rows),
          'file': files[i].split('/').last,
          'name': names[i],
        }
    ]));
    // ignore: avoid_print
    print('联系表已生成到 $outDir ：${files.length} 张皮肤，共 $pages 页');

    final pngs = Directory(outDir)
        .listSync()
        .whereType<File>()
        .where((f) => f.path.endsWith('.png'))
        .toList();
    expect(pngs, hasLength(math.max(1, pages)));
  }, timeout: const Timeout(Duration(minutes: 10)));
}
