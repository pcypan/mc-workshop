// 两目录 3D 对比：左 = 目录 A，右 = 目录 B（同名 png）。
//
// 用法：flutter test tools\ab_dir_3d.dart
//   DIR_A=assets\builtin_skins  DIR_B=build\ab_cg  NAMES=a.png,b.png
//   OUT=build\ab_dir.png  VIEW=0（0 正面 / 1 左前 / 2 背 / 3 右后）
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
  final buf = await ui.ImmutableBuffer.fromUint8List(rgba);
  final desc = ui.ImageDescriptor.raw(buf,
      width: w, height: h, pixelFormat: ui.PixelFormat.rgba8888);
  final codec = await desc.instantiateCodec();
  final img = (await codec.getNextFrame()).image;
  final png = await img.toByteData(format: ui.ImageByteFormat.png);
  File(path).writeAsBytesSync(png!.buffer.asUint8List());
}

void main() {
  test('两目录 3D 对比', () async {
    final a = Platform.environment['DIR_A'] ?? 'assets/builtin_skins';
    final b = Platform.environment['DIR_B'] ?? 'build/ab_cg';
    final out = Platform.environment['OUT'] ?? 'build/ab_dir.png';
    final view = int.tryParse(Platform.environment['VIEW'] ?? '0') ?? 0;
    final names = (Platform.environment['NAMES'] ?? '').split(',')
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toList();
    expect(names, isNotEmpty, reason: 'NAMES 不能为空');

    const cell = 200;
    final w = cell * 2;
    final h = cell * names.length;
    final canvas = Uint8List(w * h * 4);
    for (var i = 0; i < canvas.length; i += 4) {
      canvas[i] = 0x20;
      canvas[i + 1] = 0x22;
      canvas[i + 2] = 0x28;
      canvas[i + 3] = 0xFF;
    }

    for (var i = 0; i < names.length; i++) {
      final n = names[i];
      for (var col = 0; col < 2; col++) {
        final dir = col == 0 ? a : b;
        final f = File('$dir/$n');
        if (!f.existsSync()) {
          // ignore: avoid_print
          print('缺图 $dir/$n');
          continue;
        }
        final skin = await _rgba(f.readAsBytesSync());
        final patch = renderOrthographic(skin, cell, cell);
        const prow = cell * 4;
        final ox = col * cell;
        final oy = i * cell;
        for (var y = 0; y < cell; y++) {
          for (var x = 0; x < cell; x++) {
            final si = (y * prow + view * cell + x) * 4;
            final di = ((oy + y) * w + (ox + x)) * 4;
            canvas[di] = patch[si];
            canvas[di + 1] = patch[si + 1];
            canvas[di + 2] = patch[si + 2];
            canvas[di + 3] = 0xFF;
          }
        }
      }
    }

    Directory('build').createSync(recursive: true);
    await _writePng(canvas, w, h, out);
    // ignore: avoid_print
    print('已写入 $out  ${w}x$h（左 $a / 右 $b，view=$view）');
  }, timeout: const Timeout(Duration(minutes: 10)));
}
