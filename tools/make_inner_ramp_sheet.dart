// 生成「内层色阶 6 阶分支」改动前后的并排对照图。
//
// 只挑 `rampSteps=6` 且内层主色明度 >= 0.60 的配方——那是本次改动
// **唯一真正生效**的集合。其余配方像素完全不变，画出来只会浪费版面。
//
// 输出：`D:/MCWorkshop/_skin_inner_ramp.png`
// 每行一个配方：左 = 改动前（5 阶）· 右 = 改动后（6 阶分支）
//
// 用法：flutter test tools/make_inner_ramp_sheet.dart
import 'dart:convert';
import 'dart:io';
import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';

import 'package:mc_localizer_flutter/core/recipe_generator.dart';
import 'package:mc_localizer_flutter/core/skin_recipe.dart';
import 'package:mc_localizer_flutter/launcher/pixel_skin_painter.dart';

const List<String> _sources = [
  'tools/character_recipes.json',
  'tools/builtin_recipes.json',
  'tools/demo_recipes.json',
];

const int _scale = 5;
const int _pad = 6;
const String _out = 'D:/MCWorkshop/_skin_inner_ramp.png';

/// 取内层主色明度（与 `_innerSkinRamp` 同口径）。
double _lumOfColor(ui.Color c) => 0.299 * c.r + 0.587 * c.g + 0.114 * c.b;

void main() {
  test('生成内层色阶改动前后对照图', () async {
    final picks = <({String name, SkinRecipe r})>[];
    for (final src in _sources) {
      for (final item in jsonDecode(File(src).readAsStringSync()) as List) {
        final m = Map<String, dynamic>.from(item as Map);
        final name = m['name'] as String;
        final recipeMap = Map<String, dynamic>.from(m['recipe'] as Map);
        final base = normalizeRenderFields(
          ensurePatternFromDescription(
            normalizeEnumFields(
              ensureInnerDetail(parseRecipeResponse(jsonEncode(recipeMap))),
            ),
            name,
          ),
        );
        if (base.outer.rampSteps != 6) continue;
        final c = base.color(base.body.base);
        if (c == null) continue;
        if (_lumOfColor(c) < 0.60) continue;
        picks.add((name: name, r: base));
      }
    }
    picks.sort((a, b) => a.name.compareTo(b.name));

    final tile = [64.0 * _scale, 64.0 * _scale];
    final rowW = _pad + tile[0] * 2 + _pad;
    final rowH = tile[1] + _pad;
    final sheetW = rowW.ceil();
    final sheetH = (rowH * picks.length + _pad).ceil();

    final sheet = Uint8List(sheetW * sheetH * 4);
    // 深灰底，便于看清透明区域。
    for (var i = 0; i < sheet.length; i += 4) {
      sheet[i] = 24;
      sheet[i + 1] = 26;
      sheet[i + 2] = 30;
      sheet[i + 3] = 255;
    }

    void blit(Uint8List src64, int ox, int oy) {
      // 最近邻放大，保持像素边界锐利。
      for (var y = 0; y < 64 * _scale; y++) {
        final sy = y ~/ _scale;
        for (var x = 0; x < 64 * _scale; x++) {
          final sx = x ~/ _scale;
          final si = (sy * 64 + sx) * 4;
          final di = ((oy + y) * sheetW + (ox + x)) * 4;
          if (di + 3 >= sheet.length) continue;
          sheet[di] = src64[si];
          sheet[di + 1] = src64[si + 1];
          sheet[di + 2] = src64[si + 2];
          sheet[di + 3] = 255;
        }
      }
    }

    Future<Uint8List> render(SkinRecipe r) async {
      final png = await paintPixelSkin(r);
      final codec = await ui.instantiateImageCodec(Uint8List.fromList(png));
      final frame = await codec.getNextFrame();
      final data =
          await frame.image.toByteData(format: ui.ImageByteFormat.rawRgba);
      frame.image.dispose();
      return data!.buffer.asUint8List();
    }

    for (var i = 0; i < picks.length; i++) {
      final oy = _pad + (rowH * i).round();
      // 左：改动前。
      setInnerRampUsesSteps(false);
      blit(await render(picks[i].r), _pad, oy);
      // 右：改动后。
      setInnerRampUsesSteps(true);
      blit(await render(picks[i].r), _pad + tile[0].round() + _pad, oy);
    }
    setInnerRampUsesSteps(true);

    // 把 RGBA 拼成 PNG。
    final img = await _encodePng(sheet, sheetW, sheetH);
    File(_out).writeAsBytesSync(img);
    // ignore: avoid_print
    print('\n对照图已写出：$_out  ($sheetW x $sheetH, ${picks.length} 个配方)');
    // ignore: avoid_print
    print('配方：${picks.map((e) => e.name).join(', ')}');
    expect(picks, isNotEmpty);
  }, timeout: const Timeout(Duration(minutes: 10)));
}

/// 用 Flutter 自带的图片编码把 RGBA 转成 PNG。
Future<Uint8List> _encodePng(Uint8List rgba, int w, int h) async {
  final completer = ui.PictureRecorder();
  final canvas = ui.Canvas(completer);
  final img = await _decodeRaw(rgba, w, h);
  canvas.drawImage(img, ui.Offset.zero, ui.Paint());
  img.dispose();
  final pic = completer.endRecording();
  final out = await pic.toImage(w, h);
  final bytes = await out.toByteData(format: ui.ImageByteFormat.png);
  out.dispose();
  pic.dispose();
  return bytes!.buffer.asUint8List();
}

Future<ui.Image> _decodeRaw(Uint8List rgba, int w, int h) {
  final c = Completer<ui.Image>();
  ui.decodeImageFromPixels(rgba, w, h, ui.PixelFormat.rgba8888, c.complete);
  return c.future;
}
