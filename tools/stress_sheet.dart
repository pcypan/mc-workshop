// 压力测试联系表：把 build/stress_skins/ 下的皮肤拼成放大联系表，
// 每款画「正面 + 背面 + 头部特写」，用来人眼核查生成器在极限配方上的成片。
//
// 用法（在项目根目录执行）：
//   python tools/gen_stress_recipes.py
//   flutter test tools/stress_check.dart
//   flutter test tools/stress_sheet.dart
//
// 输出：build/stress_sheet.png
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';

const int _zoom = 5;

void _blit(Uint8List src, int sw, int sh, Uint8List dst, int dw, int dh,
    int sx, int sy, int sw0, int sh0, int dx, int dy) {
  for (var y = 0; y < sh0 * _zoom; y++) {
    for (var x = 0; x < sw0 * _zoom; x++) {
      final px = sx + x ~/ _zoom;
      final py = sy + y ~/ _zoom;
      if (px >= sw || py >= sh) continue;
      final si = (py * sw + px) * 4;
      final a = src[si + 3];
      if (a < 200) continue;
      final di = ((dy + y) * dw + (dx + x)) * 4;
      if (di < 0 || di + 3 >= dst.length) continue;
      dst[di] = src[si];
      dst[di + 1] = src[si + 1];
      dst[di + 2] = src[si + 2];
      dst[di + 3] = 255;
    }
  }
}

/// 画一块完整的「人形拼图」：按 UV 把 6 个面拼成正面视角的人形。
void _blitFigure(Uint8List src, int sw, int sh, Uint8List dst, int dw, int dh,
    int dx, int dy, {required bool back}) {
  // 正面视角：头(8,8,8,8) 身(20,20,8,12) 右臂(44,20,4,12) 左臂(36,52,4,12)
  //           右腿(4,20,4,12) 左腿(20,52,4,12)
  // 背面视角：头(24,8,8,8) 身(32,20,8,12) 右臂(44,20 反) 左臂(36,52)
  const u = _zoom;
  if (back) {
    _blit(src, sw, sh, dst, dw, dh, 24, 8, 8, 8, dx + 4 * u, dy + 0 * u);
    _blit(src, sw, sh, dst, dw, dh, 32, 20, 8, 12, dx + 4 * u, dy + 8 * u);
    // 背面手臂用同面（UV 只给一面，镜像即可）
    _blit(src, sw, sh, dst, dw, dh, 44, 20, 4, 12, dx + 0 * u, dy + 8 * u);
    _blit(src, sw, sh, dst, dw, dh, 44, 20, 4, 12, dx + 12 * u, dy + 8 * u);
    _blit(src, sw, sh, dst, dw, dh, 4, 20, 4, 12, dx + 4 * u, dy + 20 * u);
    _blit(src, sw, sh, dst, dw, dh, 4, 20, 4, 12, dx + 8 * u, dy + 20 * u);
  } else {
    _blit(src, sw, sh, dst, dw, dh, 8, 8, 8, 8, dx + 4 * u, dy + 0 * u);
    _blit(src, sw, sh, dst, dw, dh, 20, 20, 8, 12, dx + 4 * u, dy + 8 * u);
    _blit(src, sw, sh, dst, dw, dh, 44, 20, 4, 12, dx + 0 * u, dy + 8 * u);
    _blit(src, sw, sh, dst, dw, dh, 36, 52, 4, 12, dx + 12 * u, dy + 8 * u);
    _blit(src, sw, sh, dst, dw, dh, 4, 20, 4, 12, dx + 4 * u, dy + 20 * u);
    _blit(src, sw, sh, dst, dw, dh, 20, 52, 4, 12, dx + 8 * u, dy + 20 * u);
  }
}

Future<void> main() async {
  test('压力测试联系表', () async {
    final dir = Directory('build/stress_skins');
    expect(dir.existsSync(), isTrue, reason: '先跑 flutter test tools/stress_check.dart');
    final files = dir
        .listSync()
        .whereType<File>()
        .where((f) => f.path.endsWith('.png'))
        .toList()
      ..sort((a, b) => a.path.compareTo(b.path));
    expect(files.isNotEmpty, isTrue);

    const cols = 3;
    const cellW = 22 * _zoom + 20;
    const cellH = 34 * _zoom + 16;
    final rows = (files.length + cols - 1) ~/ cols;
    final dw = cols * cellW;
    final dh = rows * cellH;
    final dst = Uint8List(dw * dh * 4);
    for (var i = 0; i < dw * dh; i++) {
      dst[i * 4] = 40;
      dst[i * 4 + 1] = 40;
      dst[i * 4 + 2] = 46;
      dst[i * 4 + 3] = 255;
    }

    for (var i = 0; i < files.length; i++) {
      final codec = await ui.instantiateImageCodec(files[i].readAsBytesSync());
      final img = (await codec.getNextFrame()).image;
      final bd = await img.toByteData(format: ui.ImageByteFormat.rawRgba);
      final src = bd!.buffer.asUint8List();
      final cx = (i % cols) * cellW;
      final cy = (i ~/ cols) * cellH;
      // 正面（左侧）+ 背面（右移 11 像素宽）
      _blitFigure(src, img.width, img.height, dst, dw, dh,
          cx + 2, cy + 2, back: false);
      _blitFigure(src, img.width, img.height, dst, dw, dh,
          cx + 12 * _zoom, cy + 2, back: true);
    }

    final out = await ui.ImmutableBuffer.fromUint8List(dst);
    final desc = ui.ImageDescriptor.raw(out,
        width: dw, height: dh, pixelFormat: ui.PixelFormat.rgba8888);
    final codec2 = await desc.instantiateCodec();
    final rendered = (await codec2.getNextFrame()).image;
    final png = await rendered.toByteData(format: ui.ImageByteFormat.png);
    File('build/stress_sheet.png').writeAsBytesSync(png!.buffer.asUint8List());
    // ignore: avoid_print
    print('联系表已写入 build/stress_sheet.png（${files.length} 款，$dw×$dh）');
  }, timeout: const Timeout(Duration(minutes: 10)));
}
