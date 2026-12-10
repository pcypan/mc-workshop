// 把 PixelSkin 导出的 64×64 纹理与我们的 painter 产物并排做 3D 对照。
//
// 用法：
//   flutter test tools/skin_pixelskin_compare.dart
//
// 输入（均由外部脚本准备好）：
//   build/ps/tex_classic.png   PixelSkin 会话的 64×64 纹理
//   build/ps/ours.png          我们 painter 出的同题皮肤
// 输出：
//   build/ps/compare_3d.png    上下两排 × 四视角
//
// 之所以要复用 renderOrthographic 而不是让 PixelSkin 自己出图：它的检查图是
// 服务端渲染的，光照/视角都不受我们控制；只有同一套正交投影渲染器出的图，
// 才能公平比较「谁的衣服更实心、谁的轮廓更厚」。
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';

import 'skin_3d_preview.dart' show renderOrthographic;

Future<Uint8List> _rgba(Uint8List png) async {
  final codec = await ui.instantiateImageCodec(png);
  final img = (await codec.getNextFrame()).image;
  final bd = await img.toByteData(format: ui.ImageByteFormat.rawRgba);
  return bd!.buffer.asUint8List();
}

Future<void> _writePng(Uint8List rgba, int w, int h, String path) async {
  final buffer = await ui.ImmutableBuffer.fromUint8List(rgba);
  final desc = ui.ImageDescriptor.raw(
    buffer,
    width: w,
    height: h,
    pixelFormat: ui.PixelFormat.rgba8888,
  );
  final codec = await desc.instantiateCodec();
  final img = (await codec.getNextFrame()).image;
  final bd = await img.toByteData(format: ui.ImageByteFormat.png);
  File(path).parent.createSync(recursive: true);
  File(path).writeAsBytesSync(bd!.buffer.asUint8List());
}

void main() {
  test('PixelSkin vs 本项目 3D 对照', () async {
    const dir = 'build/ps';
    const cellW = 220;
    const cellH = 300;

    final rows = <String>['tex_classic.png', 'ours.png'];
    final imgs = <Uint8List>[];
    for (final f in rows) {
      final p = File('$dir/$f');
      if (!p.existsSync()) {
        throw StateError('缺少输入：$p');
      }
      final skin = await _rgba(p.readAsBytesSync());
      imgs.add(renderOrthographic(skin, cellW, cellH));
    }

    final gap = 6;
    final totalW = cellW * 4;
    final totalH = cellH * 2 + gap;
    final canvas = Uint8List(totalW * totalH * 4);
    // 背景统一抹成与渲染器一致的深灰，避免两张图边界混淆
    for (var i = 0; i < canvas.length; i += 4) {
      canvas[i] = 32;
      canvas[i + 1] = 34;
      canvas[i + 2] = 40;
      canvas[i + 3] = 255;
    }
    // 中间留一条亮线，明确分上下两排
    for (var x = 0; x < totalW; x++) {
      for (var y = cellH; y < cellH + gap; y++) {
        final di = (y * totalW + x) * 4;
        canvas[di] = 90;
        canvas[di + 1] = 94;
        canvas[di + 2] = 104;
        canvas[di + 3] = 255;
      }
    }
    for (var r = 0; r < imgs.length; r++) {
      final src = imgs[r];
      final dy = r * (cellH + gap);
      for (var y = 0; y < cellH; y++) {
        for (var x = 0; x < totalW; x++) {
          final si = (y * totalW + x) * 4;
          if (src[si + 3] == 0) continue;
          final di = ((dy + y) * totalW + x) * 4;
          canvas[di] = src[si];
          canvas[di + 1] = src[si + 1];
          canvas[di + 2] = src[si + 2];
          canvas[di + 3] = 255;
        }
      }
    }

    await _writePng(canvas, totalW, totalH, '$dir/compare_3d.png');
    // 单行大图，方便单独看
    await _writePng(imgs[0], totalW, cellH, '$dir/only_pixelskin.png');
    await _writePng(imgs[1], totalW, cellH, '$dir/only_ours.png');
    print('已写入 $dir/compare_3d.png (${totalW}x$totalH)');
  });
}
