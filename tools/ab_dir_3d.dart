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
    // DIRS 优先：支持 3 列以上（如 A/B/A2 三方对比）。
    final dirs = (Platform.environment['DIRS'] ?? '$a,$b')
        .split(',')
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toList();
    final out = Platform.environment['OUT'] ?? 'build/ab_dir.png';
    final view = int.tryParse(Platform.environment['VIEW'] ?? '0') ?? 0;
    final cell = int.tryParse(Platform.environment['CELL'] ?? '200') ?? 200;
    final names = (Platform.environment['NAMES'] ?? '').split(',')
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toList();
    expect(names, isNotEmpty, reason: 'NAMES 不能为空');

    final w = cell * dirs.length;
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
      for (var col = 0; col < dirs.length; col++) {
        final dir = dirs[col];
        final f = File('$dir/$n');
        if (!f.existsSync()) {
          // ignore: avoid_print
          print('缺图 $dir/$n');
          continue;
        }
        final skin = await _rgba(f.readAsBytesSync());
        // 同目录下同名 _cape.png 存在就一起渲染（披风是独立 64×32 图）。
        Uint8List? cape;
        final capeFile = File('$dir/${n.replaceAll('.png', '_cape.png')}');
        if (capeFile.existsSync()) {
          cape = await _rgba(capeFile.readAsBytesSync());
        }
        final patch = renderOrthographic(skin, cell, cell, cape: cape);
        final prow = cell * 4;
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
    print('已写入 $out  ${w}x$h（${dirs.join(" | ")}，view=$view）');
  }, timeout: const Timeout(Duration(minutes: 10)));
}
