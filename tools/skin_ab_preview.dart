// 内层色阶改动的前后对照：同一批角色，上排旧逻辑、下排新逻辑，四视角。
//
// 用法：flutter test tools/skin_ab_preview.dart
// 输出：build/preview_ab_inner.png
//
// 为什么必须看图：数字能把「倍数」压下来，但压过头就是体积感消失。
// 源码里记过一次教训——拉宽色阶后整组皮肤对比度全偏高、失去个体差异，
// 最后不得不收回一档。这次改的是提亮上限，同样只能用眼睛验收。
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

void main() {
  test('内层色阶 A/B 四视角对照', () async {
    // 选取覆盖深/中/浅三档主色的代表角色
    const picks = {
      'Reaper Emissary', // 近黑 #1A1A22
      'Cursed Sealbearer', // 深蓝 #1E2438
      'Emberleaf Breather', // 深绿 #1C3A2A
      'Forge Knight', // 深棕 #3A3230
      'Verdant Bladebearer', // 中绿 #2F6B45
      'Grandline Corsair', // 中红 #D8342E
      'Academy Esper', // 深灰蓝 #2A2A38
      'Tidecaller Dancer', // 浅青 #9FE0F0
      'Thunderstep Ronin', // 金黄 #D8A62E
      'Sunfire Voyager', // 橙 #E8611C
    };

    final raw = jsonDecode(File('tools/character_recipes.json').readAsStringSync()) as List;
    final chosen = <SkinRecipe>[];
    for (final item in raw) {
      final r = SkinRecipe.fromJson(((item as Map)['recipe'] as Map).cast<String, dynamic>());
      if (picks.contains(r.name)) chosen.add(r);
    }
    chosen.sort((a, b) => a.name.compareTo(b.name));

    // renderOrthographic 返回「四视角横向拼接」的图，宽度是单元格的 4 倍。
    const cell = 120;
    const patchW = cell * 4;
    const cols = 3;
    const rows = 2; // 上排 old、下排 new
    final perRow = ((chosen.length + cols - 1) ~/ cols);
    final w = patchW * cols;
    final h = cell * perRow * rows;

    final canvas = Uint8List(w * h * 4);
    for (var i = 0; i < canvas.length; i += 4) {
      canvas[i] = 0x20;
      canvas[i + 1] = 0x22;
      canvas[i + 2] = 0x28;
      canvas[i + 3] = 0xFF;
    }

    for (var pass = 0; pass < 2; pass++) {
      setLegacyInnerRamp(pass == 0);
      for (var i = 0; i < chosen.length; i++) {
        final png = await paintPixelSkin(chosen[i]);
        final skin = await _rgba(png); // renderOrthographic 需要解码后的 RGBA
        final patch = renderOrthographic(skin, cell, cell);
        final col = i % cols;
        final rowInGroup = i ~/ cols;
        final ox = col * patchW;
        final oy = (pass * perRow + rowInGroup) * cell;
        for (var y = 0; y < cell; y++) {
          for (var x = 0; x < patchW; x++) {
            final si = (y * patchW + x) * 4;
            final di = ((oy + y) * w + (ox + x)) * 4;
            canvas[di] = patch[si];
            canvas[di + 1] = patch[si + 1];
            canvas[di + 2] = patch[si + 2];
            canvas[di + 3] = 0xFF;
          }
        }
      }
    }
    setLegacyInnerRamp(false);

    Directory('build').createSync(recursive: true);
    await _writePng(canvas, w, h, 'build/preview_ab_inner.png');
    print('已写入 build/preview_ab_inner.png  ${w}x$h');
    print('上排 = 旧内层色阶（${chosen.length} 个角色），下排 = 新内层色阶');
    print('顺序：${chosen.map((e) => e.name).join(' / ')}');
  }, timeout: const Timeout(Duration(minutes: 10)));
}
