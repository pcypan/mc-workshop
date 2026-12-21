// 锁盘颗粒强度三档对比：0.30 / 0.45 / 0.60。
//
// 每张皮肤四個版式：无颗粒（基准）/ 0.30 / 0.45 / 0.60，12 倍放大。
// 用法：flutter test tools/lock_grain_tune.dart
// 产物：build/lock_grain_tune.png
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/skin_recipe.dart';
import 'package:mc_localizer_flutter/launcher/pixel_skin_painter.dart';

const _picks = <String>[
  'dragonball-warrior.png',
  'bubblegum-brawler.png',
  'petal-medic.png',
  'paperbag-jester.png',
];

const _files = <String>[
  'tools/builtin_recipes.json',
  'tools/demo_recipes.json',
  'tools/character_recipes.json',
  'tools/replacement_recipes.json',
  'tools/daily_recipes.json',
];

const _grains = <double>[0.0, 0.30, 0.45, 0.60];

void main() {
  test('锁盘颗粒强度对比', () async {
    final font = File(r'C:\Windows\Fonts\simhei.ttf').readAsBytesSync();
    await (FontLoader('CliFont')
          ..addFont(Future<ByteData>.value(ByteData.view(font.buffer))))
        .load();

    final want = {for (final p in _picks) p: true};
    final found = <String, Map>{};
    for (final f in _files) {
      if (!File(f).existsSync()) continue;
      for (final raw in jsonDecodeList(File(f).readAsStringSync())) {
        final file = (raw as Map)['file'] as String;
        if (want.containsKey(file) && !found.containsKey(file)) {
          found[file] = raw.cast<String, dynamic>();
        }
      }
    }

    const fig = 168, figH = 336, gap = 8, labelH = 18, pad = 14;
    const perRow = 2;
    final rows = (found.length + perRow - 1) ~/ perRow;
    final blockW = _grains.length * (fig + gap);
    final imgW = pad * 2 + perRow * blockW + (perRow - 1) * 20;
    final imgH = pad * 2 + rows * (figH + labelH + 18);

    final rec = ui.PictureRecorder();
    final canvas = ui.Canvas(rec);
    canvas.drawRect(
      ui.Rect.fromLTWH(0, 0, imgW.toDouble(), imgH.toDouble()),
      ui.Paint()..color = const ui.Color(0xFFF1F3F6),
    );

    void text(String s, double x, double y, double w) {
      final pb = ui.ParagraphBuilder(ui.ParagraphStyle(
        fontFamily: 'CliFont',
        fontSize: 11,
        textAlign: ui.TextAlign.center,
      ))
        ..pushStyle(ui.TextStyle(color: const ui.Color(0xFF3A3D42)))
        ..addText(s);
      final p = pb.build()..layout(ui.ParagraphConstraints(width: w));
      canvas.drawParagraph(p, ui.Offset(x, y));
    }

    var i = 0;
    for (final entry in found.entries) {
      final col = i % perRow, row = i ~/ perRow;
      final x0 = pad + col * (blockW + 20);
      final y0 = pad + row * (figH + labelH + 18);
      final recipeMap = (entry.value['recipe'] as Map).cast<String, dynamic>();

      for (var gi = 0; gi < _grains.length; gi++) {
        final g = _grains[gi];
        if (g == 0) {
          setNoisePaletteLocked(false);
        } else {
          setNoisePaletteLocked(true);
          setLockGrainCoverage(g);
        }
        final png = await paintPixelSkin(parseRecipeResponse(jsonEncode(recipeMap)));
        final im = await _figure(png);
        final x = x0 + gi * (fig + gap);
        canvas.drawImageRect(
            im,
            ui.Rect.fromLTWH(0, 0, 16, 32),
            ui.Rect.fromLTWH(x.toDouble(), y0.toDouble(), fig.toDouble(),
                figH.toDouble()),
            ui.Paint()..filterQuality = ui.FilterQuality.none);
        im.dispose();
        text(g == 0 ? '无颗粒' : '覆盖率 ${g.toStringAsFixed(2)}', x.toDouble(),
            (y0 + figH).toDouble(), fig.toDouble());
      }
      setNoisePaletteLocked(null);
      setLockGrainCoverage(null);
      text(entry.key, x0.toDouble(), (y0 - 16).toDouble(), blockW.toDouble());
      i++;
    }

    final pic = rec.endRecording();
    final img = await pic.toImage(imgW.toInt(), imgH.toInt());
    final png = await img.toByteData(format: ui.ImageByteFormat.png);
    img.dispose();
    pic.dispose();
    File('build/lock_grain_tune.png').writeAsBytesSync(png!.buffer.asUint8List());
    // ignore: avoid_print
    print('颗粒三档 → build/lock_grain_tune.png (${imgW.toInt()}x${imgH.toInt()})');
  }, timeout: const Timeout(Duration(minutes: 10)));
}

List<dynamic> jsonDecodeList(String s) => jsonDecode(s) as List<dynamic>;

Future<ui.Image> _figure(Uint8List png) async {
  final codec = await ui.instantiateImageCodec(png);
  final src = (await codec.getNextFrame()).image;
  final data = (await src.toByteData(format: ui.ImageByteFormat.rawRgba))!
      .buffer
      .asUint8List();
  src.dispose();
  const aw = 16, ah = 32;
  final out = Uint8List(aw * ah * 4);
  void blit(int sx, int sy, int sw, int sh, int dx, int dy) {
    for (var y = 0; y < sh; y++) {
      for (var x = 0; x < sw; x++) {
        final si = ((sy + y) * 64 + (sx + x)) * 4;
        final di = ((dy + y) * aw + (dx + x)) * 4;
        out[di] = data[si];
        out[di + 1] = data[si + 1];
        out[di + 2] = data[si + 2];
        out[di + 3] = data[si + 3];
      }
    }
  }

  blit(44, 20, 4, 12, 0, 8);
  blit(36, 52, 4, 12, 12, 8);
  blit(20, 20, 8, 12, 4, 8);
  blit(4, 20, 4, 12, 4, 20);
  blit(20, 52, 4, 12, 8, 20);
  blit(8, 8, 8, 8, 4, 0);
  final got = <ui.Image>[];
  ui.decodeImageFromPixels(
      out, aw, ah, ui.PixelFormat.rgba8888, (im) => got.add(im));
  while (got.isEmpty) {
    await Future<void>.delayed(const Duration(milliseconds: 4));
  }
  return got.first;
}
