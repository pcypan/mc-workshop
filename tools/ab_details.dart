// 小件（微件）绘制对照：同一角色，逐行换一种 detail。
//
// 用法：flutter test tools/ab_details.dart
//   RECIPES=build/regen/new5.json（默认）  PICK=角色名（默认取第一个）
//
// 行顺序：none / buttons / zipper / pocket / stitch / patch / belt
// 每行 = 该版本的 4 视角。看正面第一格就知道小件画在哪、够不够显眼。
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/skin_recipe.dart';
import 'package:mc_localizer_flutter/launcher/pixel_skin_painter.dart';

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

const _kinds = [
  'none',
  'buttons',
  'zipper',
  'pocket',
  'stitch',
  'patch',
  'belt',
];

void main() {
  test('小件绘制对照', () async {
    final path = Platform.environment['RECIPES'] ?? 'build/regen/new5.json';
    final pick = Platform.environment['PICK'] ?? '';
    final out = Platform.environment['OUT'] ?? 'build/preview_details.png';
    final raw = jsonDecode(File(path).readAsStringSync()) as List;
    final items = raw
        .map((e) => ((e as Map)['recipe'] as Map).cast<String, dynamic>())
        .toList();
    final json = items.firstWhere(
        (m) => pick.isEmpty || m['name'] == pick,
        orElse: () => items.first);

    const cell = 200;
    const patchW = cell * 4;
    final w = patchW;
    final h = cell * _kinds.length;
    final canvas = Uint8List(w * h * 4);
    for (var i = 0; i < canvas.length; i += 4) {
      canvas[i] = 0x20;
      canvas[i + 1] = 0x22;
      canvas[i + 2] = 0x28;
      canvas[i + 3] = 0xFF;
    }

    final skins = <Uint8List>[];
    for (var k = 0; k < _kinds.length; k++) {
      final m = Map<String, dynamic>.from(json);
      final body = Map<String, dynamic>.from((m['body'] as Map?) ?? {});
      body['detail'] = _kinds[k];
      m['body'] = body;
      final r = SkinRecipe.fromJson(m);
      final skin = await _rgba(await paintPixelSkin(r));
      skins.add(skin);
      final patch = renderOrthographic(skin, cell, cell);
      // ignore: avoid_print
      print('${r.name}  detail=${_kinds[k]}');
      final oy = k * cell;
      for (var y = 0; y < cell; y++) {
        for (var x = 0; x < patchW; x++) {
          final si = (y * patchW + x) * 4;
          final di = ((oy + y) * w + x) * 4;
          canvas[di] = patch[si];
          canvas[di + 1] = patch[si + 1];
          canvas[di + 2] = patch[si + 2];
          canvas[di + 3] = 0xFF;
        }
      }
    }

    Directory('build').createSync(recursive: true);
    await _writePng(canvas, w, h, out);
    // ignore: avoid_print
    print('已写入 $out  ${w}x$h（行序：${_kinds.join(" / ")}）');

    // 正面 UV 放大：躯干正面在 (20,20) 的 8×12。64×64 上 1 像素就是 1 像素，
    // 只有按整数倍放大才能判断小件的位置与对比是否成立。
    const zoom = 26;
    const fw = 8, fh = 12;
    final uw = fw * zoom, uh = fh * zoom;
    final uvCanvas = Uint8List(uw * _kinds.length * uh * 4);
    for (var y = 0; y < _kinds.length * uh; y++) {
      for (var x = 0; x < uw; x++) {
        final k = y ~/ uh;
        final sy = 20 + (y % uh) ~/ zoom;
        final sx = 20 + x ~/ zoom;
        final si = (sy * 64 + sx) * 4;
        final di = (y * uw + x) * 4;
        final a = skins[k][si + 3];
        uvCanvas[di] = skins[k][si];
        uvCanvas[di + 1] = skins[k][si + 1];
        uvCanvas[di + 2] = skins[k][si + 2];
        uvCanvas[di + 3] = a == 0 ? 0xFF : a;
      }
    }
    await _writePng(uvCanvas, uw, uh * _kinds.length,
        'build/preview_details_uv.png');
    // ignore: avoid_print
    print('已写入 build/preview_details_uv.png  ${uw}x${uh * _kinds.length}');
  }, timeout: const Timeout(Duration(minutes: 10)));
}
