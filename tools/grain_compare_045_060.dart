// 0.45 vs 0.60 锁盘颗粒对比（全离线渲染，不动 assets）。
//
// 产物：
//   build/grain_045_vs_060.png   6 张 × [0.45 | 0.60]，10 倍放大看颗粒质感
//   build/grain_ui_scale.png     8 张 × [0.45 | 0.60]，3 倍 DPR 下的真机卡片尺寸观感
//   stdout 打印每张皮肤两档之间的改动像素数
//
// 用法：flutter test tools/grain_compare_045_060.dart
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/skin_recipe.dart';
import 'package:mc_localizer_flutter/launcher/pixel_skin_painter.dart';

const _zoomPicks = <String>[
  'dragonball-warrior.png',
  'bubblegum-brawler.png',
  'petal-medic.png',
  'paperbag-jester.png',
  'astro-boy-frame.png',
  'crimson-castle-heir.png',
];

const _uiPicks = <String>[
  'dragonball-warrior.png',
  'bubblegum-brawler.png',
  'petal-medic.png',
  'paperbag-jester.png',
  'astro-boy-frame.png',
  'crimson-castle-heir.png',
  'leaf-village-sprinter.png',
  'skate-pop.png',
];

const _files = <String>[
  'tools/builtin_recipes.json',
  'tools/demo_recipes.json',
  'tools/character_recipes.json',
  'tools/replacement_recipes.json',
  'tools/daily_recipes.json',
];

const _grains = <double>[0.45, 0.60];

void main() {
  test('0.45 vs 0.60 颗粒对比', () async {
    final font = File(r'C:\Windows\Fonts\simhei.ttf').readAsBytesSync();
    await (FontLoader('CliFont')
          ..addFont(Future<ByteData>.value(ByteData.view(font.buffer))))
        .load();

    final recipes = <String, Map>{};
    for (final f in _files) {
      if (!File(f).existsSync()) continue;
      for (final raw in (jsonDecode(File(f).readAsStringSync()) as List)) {
        final file = (raw as Map)['file'] as String;
        recipes.putIfAbsent(file, () => raw.cast<String, dynamic>());
      }
    }

    // 先算全量统计：0.60 相对 0.45 改了多少像素
    var changed = 0, total = 0;
    final perSkin = <String, int>{};
    for (final e in recipes.entries) {
      final a = await _bake(e.value, 0.45);
      final b = await _bake(e.value, 0.60);
      var c = 0;
      for (var i = 0; i < a.length; i += 4) {
        if (a[i] != b[i] || a[i + 1] != b[i + 1] || a[i + 2] != b[i + 2]) {
          c++;
        }
      }
      perSkin[e.key] = c;
      changed += c;
      total += 64 * 64;
    }
    final avg = perSkin.values.reduce((a, b) => a + b) / perSkin.length;
    // ignore: avoid_print
    print('全量 ${perSkin.length} 张：0.60 相对 0.45 共改 $changed 像素 '
        '(${(changed * 100 / total).toStringAsFixed(2)}%)，平均每张 ${avg.toStringAsFixed(0)} 像素');

    await _zoomSheet(recipes);
    await _uiSheet(recipes);
    await _diffSheet(recipes);
  }, timeout: const Timeout(Duration(minutes: 15)));
}

Future<Uint8List> _bake(Map recipe, double grain) async {
  setNoisePaletteLocked(true);
  setLockGrainCoverage(grain);
  final png = await paintPixelSkin(
      parseRecipeResponse(jsonEncode(recipe['recipe'])));
  setNoisePaletteLocked(null);
  setLockGrainCoverage(null);
  final codec = await ui.instantiateImageCodec(png);
  final im = (await codec.getNextFrame()).image;
  final data = (await im.toByteData(format: ui.ImageByteFormat.rawRgba))!
      .buffer
      .asUint8List();
  im.dispose();
  return data;
}

/// UV 图纸 → 16×32 正面小人
Uint8List _figureRaw(Uint8List data) {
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
  return out;
}

Future<ui.Image> _figureImage(Uint8List uv) async {
  final raw = _figureRaw(uv);
  final got = <ui.Image>[];
  ui.decodeImageFromPixels(raw, 16, 32, ui.PixelFormat.rgba8888,
      (im) => got.add(im));
  while (got.isEmpty) {
    await Future<void>.delayed(const Duration(milliseconds: 4));
  }
  return got.first;
}

void _label(ui.Canvas c, String s, double x, double y, double w,
    {double size = 11, ui.Color color = const ui.Color(0xFF3A3D42)}) {
  final pb = ui.ParagraphBuilder(ui.ParagraphStyle(
    fontFamily: 'CliFont',
    fontSize: size,
    textAlign: ui.TextAlign.center,
  ))
    ..pushStyle(ui.TextStyle(color: color))
    ..addText(s);
  final p = pb.build()..layout(ui.ParagraphConstraints(width: w));
  c.drawParagraph(p, ui.Offset(x, y));
}

Future<void> _zoomSheet(Map<String, Map> recipes) async {
  const fig = 200, figH = 400, gap = 10, labelH = 18, pad = 16;
  final picks = _zoomPicks.where(recipes.containsKey).toList();
  const perRow = 2;
  final blockW = _grains.length * (fig + gap);
  final rows = (picks.length + perRow - 1) ~/ perRow;
  final imgW = pad * 2 + perRow * blockW + (perRow - 1) * 24;
  final imgH = pad * 2 + rows * (figH + labelH + 34);

  final rec = ui.PictureRecorder();
  final c = ui.Canvas(rec);
  c.drawRect(ui.Rect.fromLTWH(0, 0, imgW.toDouble(), imgH.toDouble()),
      ui.Paint()..color = const ui.Color(0xFFF1F3F6));

  var i = 0;
  for (final name in picks) {
    final col = i % perRow;
    final x0 = pad + col * (blockW + 24);
    final y0 = pad + (i ~/ perRow) * (figH + labelH + 34);
    for (var gi = 0; gi < _grains.length; gi++) {
      final g = _grains[gi];
      final uv = await _bake(recipes[name]!, g);
      final im = await _figureImage(uv);
      final x = (x0 + gi * (fig + gap)).toDouble();
      c.drawImageRect(
          im,
          ui.Rect.fromLTWH(0, 0, 16, 32),
          ui.Rect.fromLTWH(x, y0.toDouble(), fig.toDouble(), figH.toDouble()),
          ui.Paint()..filterQuality = ui.FilterQuality.none);
      im.dispose();
      _label(c, '覆盖率 ${g.toStringAsFixed(2)}', x, (y0 + figH).toDouble(),
          fig.toDouble());
    }
    _label(c, name, x0.toDouble(), (y0 - 18).toDouble(),
        (fig * 2 + gap).toDouble(), size: 13);
    i++;
  }

  final pic = rec.endRecording();
  final img = await pic.toImage(imgW, imgH);
  final png = await img.toByteData(format: ui.ImageByteFormat.png);
  img.dispose();
  pic.dispose();
  File('build/grain_045_vs_060.png')
      .writeAsBytesSync(png!.buffer.asUint8List());
  // ignore: avoid_print
  print('放大对比 → build/grain_045_vs_060.png (${imgW}x$imgH)');
}

Future<void> _uiSheet(Map<String, Map> recipes) async {
  // UI 里小人舞台逻辑尺寸约 80×160，3 倍 DPR → 240×480 物理像素
  const fig = 120, figH = 240, gap = 10, labelH = 16, pad = 16;
  final picks = _uiPicks.where(recipes.containsKey).toList();
  final blockW = _grains.length * (fig + gap);
  const perRow = 4;
  final rows = (picks.length + perRow - 1) ~/ perRow;
  final imgW = pad * 2 + perRow * blockW + (perRow - 1) * 16;
  final imgH = pad * 2 + rows * (figH + labelH + 30);

  final rec = ui.PictureRecorder();
  final c = ui.Canvas(rec);
  c.drawRect(ui.Rect.fromLTWH(0, 0, imgW.toDouble(), imgH.toDouble()),
      ui.Paint()..color = const ui.Color(0xFFF1F3F6));

  var i = 0;
  for (final name in picks) {
    final col = i % perRow;
    final x0 = pad + col * (blockW + 16);
    final y0 = pad + (i ~/ perRow) * (figH + labelH + 30);
    for (var gi = 0; gi < _grains.length; gi++) {
      final g = _grains[gi];
      final uv = await _bake(recipes[name]!, g);
      final im = await _figureImage(uv);
      final x = (x0 + gi * (fig + gap)).toDouble();
      c.drawImageRect(
          im,
          ui.Rect.fromLTWH(0, 0, 16, 32),
          ui.Rect.fromLTWH(x, y0.toDouble(), fig.toDouble(), figH.toDouble()),
          ui.Paint()..filterQuality = ui.FilterQuality.none);
      im.dispose();
      _label(c, '覆盖率 ${g.toStringAsFixed(2)}', x, (y0 + figH).toDouble(),
          fig.toDouble(), size: 10);
    }
    _label(c, name, x0.toDouble(), (y0 - 16).toDouble(),
        (fig * 2 + gap).toDouble(), size: 12);
    i++;
  }

  final pic = rec.endRecording();
  final img = await pic.toImage(imgW, imgH);
  final png = await img.toByteData(format: ui.ImageByteFormat.png);
  img.dispose();
  pic.dispose();
  File('build/grain_ui_scale.png')
      .writeAsBytesSync(png!.buffer.asUint8List());
  // ignore: avoid_print
  print('真机尺寸观感 → build/grain_ui_scale.png (${imgW}x$imgH)');
}

Future<void> _diffSheet(Map<String, Map> recipes) async {
  const picks = <String>[
    'dragonball-warrior.png',
    'petal-medic.png',
    'crimson-castle-heir.png',
    'leaf-village-sprinter.png',
  ];
  const fig = 180, figH = 360, gap = 10, labelH = 16, pad = 16;
  final list = picks.where(recipes.containsKey).toList();
  final blockW = 3 * (fig + gap);
  const perRow = 2;
  final rows = (list.length + perRow - 1) ~/ perRow;
  final imgW = pad * 2 + perRow * blockW + (perRow - 1) * 24;
  final imgH = pad * 2 + rows * (figH + labelH + 34);

  final rec = ui.PictureRecorder();
  final c = ui.Canvas(rec);
  c.drawRect(ui.Rect.fromLTWH(0, 0, imgW.toDouble(), imgH.toDouble()),
      ui.Paint()..color = const ui.Color(0xFFF1F3F6));

  var i = 0;
  for (final name in list) {
    final col = i % perRow;
    final x0 = pad + col * (blockW + 24);
    final y0 = pad + (i ~/ perRow) * (figH + labelH + 34);
    final a = _figureRaw(await _bake(recipes[name]!, 0.45));
    final b = _figureRaw(await _bake(recipes[name]!, 0.60));
    // 差异图：改动的像素涂洋红，未改动的保留 40% 灰
    final d = Uint8List(16 * 32 * 4);
    for (var p = 0; p < 16 * 32; p++) {
      final o = p * 4;
      final changedPx =
          a[o] != b[o] || a[o + 1] != b[o + 1] || a[o + 2] != b[o + 2];
      if (a[o + 3] == 0) {
        d[o + 3] = 0;
        continue;
      }
      if (changedPx) {
        d[o] = 226;
        d[o + 1] = 40;
        d[o + 2] = 160;
        d[o + 3] = 255;
      } else {
        final g = ((a[o] + a[o + 1] + a[o + 2]) / 3 * 0.35 + 160).round();
        d[o] = g;
        d[o + 1] = g;
        d[o + 2] = g;
        d[o + 3] = 255;
      }
    }
    final raws = <Uint8List>[a, b, d];
    final labels = <String>['0.45', '0.60', '差异像素'];
    for (var k = 0; k < 3; k++) {
      final got = <ui.Image>[];
      ui.decodeImageFromPixels(raws[k], 16, 32, ui.PixelFormat.rgba8888,
          (im) => got.add(im));
      while (got.isEmpty) {
        await Future<void>.delayed(const Duration(milliseconds: 4));
      }
      final im = got.first;
      final x = (x0 + k * (fig + gap)).toDouble();
      c.drawImageRect(
          im,
          ui.Rect.fromLTWH(0, 0, 16, 32),
          ui.Rect.fromLTWH(x, y0.toDouble(), fig.toDouble(), figH.toDouble()),
          ui.Paint()..filterQuality = ui.FilterQuality.none);
      im.dispose();
      _label(c, labels[k], x, (y0 + figH).toDouble(), fig.toDouble(), size: 11);
    }
    _label(c, name, x0.toDouble(), (y0 - 16).toDouble(),
        (fig * 2 + gap).toDouble(), size: 12);
    i++;
  }

  final pic = rec.endRecording();
  final img = await pic.toImage(imgW, imgH);
  final png = await img.toByteData(format: ui.ImageByteFormat.png);
  img.dispose();
  pic.dispose();
  File('build/grain_diff_map.png')
      .writeAsBytesSync(png!.buffer.asUint8List());
  // ignore: avoid_print
  print('差异像素图 → build/grain_diff_map.png (${imgW}x$imgH)');
}
