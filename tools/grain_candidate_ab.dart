// 锁盘颗粒「候选色对」放宽程度三档对比（覆盖率固定 0.45）。
//
// A 旧档（v1.10.21 发布值）：色相 8° / 明度比 0.82~1.22 / 彩度差 16 / 该色 ≥6 次
// B 现网（默认值）：色相 12° / 明度比 0.78~1.26 / 彩度差 24 / 该色 ≥4 次
// C 大放：色相 18° / 明度比 0.72~1.34 / 彩度差 34 / 该色 ≥3 次
//
// 产物：
//   build/grain_candidate_ab.png   6 张 × A/B/C，10 倍放大
//   build/grain_candidate_ui.png   8 张 × A/B/C，真机卡片尺寸
//   stdout：每档相对「无颗粒」改了多少像素（全量 246 张平均）
//
// 用法：flutter test tools/grain_candidate_ab.dart
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/skin_recipe.dart';
import 'package:mc_localizer_flutter/launcher/pixel_skin_painter.dart';

class _Variant {
  const _Variant(this.label, this.hue, this.lo, this.hi, this.chroma, this.minN);
  final String label;
  final double hue, lo, hi, chroma;
  final int minN;
}

const _variants = <_Variant>[
  _Variant('A 旧档 8/±22%/16/6', 8, 0.82, 1.22, 16, 6),
  _Variant('B 现网 12/±26%/24/4', 12, 0.78, 1.26, 24, 4),
  _Variant('C 大放 18/±34%/34/3', 18, 0.72, 1.34, 34, 3),
];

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

const _coverage = 0.45;

void main() {
  test('候选闸门放宽三档对比', () async {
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

    // 全量统计：每档相对「无颗粒基准」改动的像素数
    final sums = <String, int>{for (final v in _variants) v.label: 0};
    final base = <String, Uint8List>{};
    for (final e in recipes.entries) {
      base[e.key] = await _bake(e.value, variant: null);
    }
    for (final v in _variants) {
      for (final e in recipes.entries) {
        final uv = await _bake(e.value, variant: v);
        final b = base[e.key]!;
        var c = 0;
        for (var i = 0; i < uv.length; i += 4) {
          if (uv[i] != b[i] || uv[i + 1] != b[i + 1] || uv[i + 2] != b[i + 2]) {
            c++;
          }
        }
        sums[v.label] = sums[v.label]! + c;
      }
    }
    final n = recipes.length;
    for (final v in _variants) {
      // ignore: avoid_print
      print('${v.label}：平均每张改 ${(sums[v.label]! / n).toStringAsFixed(0)} 像素');
    }

    await _zoomSheet(recipes);
    await _uiSheet(recipes);
  }, timeout: const Timeout(Duration(minutes: 20)));
}

Future<Uint8List> _bake(Map recipe, {_Variant? variant}) async {
  if (variant == null) {
    setNoisePaletteLocked(false);
    setLockGrainCoverage(0);
  } else {
    setNoisePaletteLocked(true);
    setLockGrainCoverage(_coverage);
    setLockGrainCandidates(
      hueTol: variant.hue,
      lightLo: variant.lo,
      lightHi: variant.hi,
      chromaTol: variant.chroma,
      minCount: variant.minN,
    );
  }
  final png = await paintPixelSkin(
      parseRecipeResponse(jsonEncode(recipe['recipe'])));
  setNoisePaletteLocked(null);
  setLockGrainCoverage(null);
  setLockGrainCandidates();
  final codec = await ui.instantiateImageCodec(png);
  final im = (await codec.getNextFrame()).image;
  final data = (await im.toByteData(format: ui.ImageByteFormat.rawRgba))!
      .buffer
      .asUint8List();
  im.dispose();
  return data;
}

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
  final got = <ui.Image>[];
  ui.decodeImageFromPixels(
      _figureRaw(uv), 16, 32, ui.PixelFormat.rgba8888, (im) => got.add(im));
  while (got.isEmpty) {
    await Future<void>.delayed(const Duration(milliseconds: 4));
  }
  return got.first;
}

void _label(ui.Canvas c, String s, double x, double y, double w,
    {double size = 11}) {
  final pb = ui.ParagraphBuilder(ui.ParagraphStyle(
    fontFamily: 'CliFont',
    fontSize: size,
    textAlign: ui.TextAlign.center,
  ))
    ..pushStyle(ui.TextStyle(color: const ui.Color(0xFF3A3D42)))
    ..addText(s);
  final p = pb.build()..layout(ui.ParagraphConstraints(width: w));
  c.drawParagraph(p, ui.Offset(x, y));
}

Future<void> _sheet(Map<String, Map> recipes, List<String> picks,
    {required double fig,
    required double figH,
    required double gap,
    required double labelH,
    required int perRow,
    required String outName,
    required double labelSize,
    required int grainCols}) async {
  const pad = 16.0;
  final list = picks.where(recipes.containsKey).toList();
  final blockW = grainCols * (fig + gap);
  final rows = (list.length + perRow - 1) ~/ perRow;
  final imgW = (pad * 2 + perRow * blockW + (perRow - 1) * 22).round();
  final imgH = (pad * 2 + rows * (figH + labelH + 32)).round();

  final rec = ui.PictureRecorder();
  final c = ui.Canvas(rec);
  c.drawRect(ui.Rect.fromLTWH(0, 0, imgW.toDouble(), imgH.toDouble()),
      ui.Paint()..color = const ui.Color(0xFFF1F3F6));

  var i = 0;
  for (final name in list) {
    final col = i % perRow;
    final x0 = pad + col * (blockW + 22);
    final y0 = pad + (i ~/ perRow) * (figH + labelH + 32);
    final cells = <MapEntry<String, Uint8List>>[
      MapEntry('无颗粒', await _bake(recipes[name]!, variant: null)),
      for (final v in _variants)
        MapEntry(v.label, await _bake(recipes[name]!, variant: v)),
    ];
    for (var k = 0; k < cells.length; k++) {
      final im = await _figureImage(cells[k].value);
      final x = x0 + k * (fig + gap);
      c.drawImageRect(
          im,
          ui.Rect.fromLTWH(0, 0, 16, 32),
          ui.Rect.fromLTWH(x, y0, fig, figH),
          ui.Paint()..filterQuality = ui.FilterQuality.none);
      im.dispose();
      _label(c, cells[k].key, x, y0 + figH, fig, size: labelSize);
    }
    _label(c, name, x0, y0 - 16, (fig * 3 + gap * 2), size: labelSize + 1);
    i++;
  }

  final pic = rec.endRecording();
  final img = await pic.toImage(imgW, imgH);
  final png = await img.toByteData(format: ui.ImageByteFormat.png);
  img.dispose();
  pic.dispose();
  File('build/$outName').writeAsBytesSync(png!.buffer.asUint8List());
  // ignore: avoid_print
  print('$outName (${imgW}x$imgH)');
}

Future<void> _zoomSheet(Map<String, Map> recipes) => _sheet(
      recipes,
      _zoomPicks,
      fig: 176,
      figH: 352,
      gap: 8,
      labelH: 16,
      perRow: 2,
      outName: 'grain_candidate_ab.png',
      labelSize: 10,
      grainCols: 4,
    );

Future<void> _uiSheet(Map<String, Map> recipes) => _sheet(
      recipes,
      _uiPicks,
      fig: 96,
      figH: 192,
      gap: 8,
      labelH: 14,
      perRow: 4,
      outName: 'grain_candidate_ui.png',
      labelSize: 9,
      grainCols: 4,
    );
