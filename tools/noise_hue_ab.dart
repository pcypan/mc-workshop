// 噪声「白混」vs「同色相微调」A/B 对照图。
//
// 对同一批配方各烘一次：
//   old —— setNoiseHueSafe(false)，旧行为（正向 lighten 朝白混，掉饱和）
//   new —— setNoiseHueSafe(true) ，同色相只抖明度
// 再把 64×64 图纸按 MC 标准 UV 拼成 16×32 正面小人放大 16 倍，
// 旁边配 8×8 脸部 24 倍特写，方便逐像素看颗粒。
//
// 用法（项目根目录）：
//   flutter test tools/noise_hue_ab.dart
// 产物：build/noise_ab/{old,new}/*.png、build/noise_hue_ab.png
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/skin_recipe.dart';
import 'package:mc_localizer_flutter/launcher/pixel_skin_painter.dart';

const _picks = <String>[
  'bubblegum-brawler.png', // 高饱和玫红，白混最吃亏
  'dragonball-warrior.png', // 亮蓝 + 橙
  'solaris-radiance.png', // 金橙
  'petal-medic.png', // 浅粉，容易被抖成灰
];

const _files = <String>[
  'tools/builtin_recipes.json',
  'tools/demo_recipes.json',
  'tools/character_recipes.json',
  'tools/replacement_recipes.json',
  'tools/daily_recipes.json',
];

void main() {
  test('噪声色相策略 A/B', () async {
    final want = {for (final p in _picks) p: true};
    final found = <String, Map>{};
    for (final f in _files) {
      if (!File(f).existsSync()) continue;
      for (final raw in jsonDecode(File(f).readAsStringSync()) as List) {
        final m = raw as Map;
        final file = m['file'] as String;
        if (want.containsKey(file) && !found.containsKey(file)) found[file] = m;
      }
    }

    final oldDir = Directory('build/noise_ab/old')..createSync(recursive: true);
    final newDir = Directory('build/noise_ab/new')..createSync(recursive: true);
    final baseDir = Directory('build/noise_ab/base')
      ..createSync(recursive: true);
    final lockedDir = Directory('build/noise_ab/locked')
      ..createSync(recursive: true);

    final oldFig = <String, ui.Image>{};
    final newFig = <String, ui.Image>{};
    final baseFig = <String, ui.Image>{};
    final lockedFig = <String, ui.Image>{};
    final cleanFig = <String, ui.Image>{};
    for (final entry in found.entries) {
      final recipeMap = (entry.value['recipe'] as Map).cast<String, dynamic>();

      // 基准：把覆盖率压到 0，等于完全不加噪声，用来量噪声本身的影响。
      setNoiseHueSafe(true);
      setNoiseCoverage(0);
      final baseImg =
          await paintPixelSkin(parseRecipeResponse(jsonEncode(recipeMap)));
      File('${baseDir.path}/${entry.key}').writeAsBytesSync(baseImg);
      baseFig[entry.key] = await _figure(baseImg);
      setNoiseCoverage(null);

      setNoiseHueSafe(false);
      final o = await paintPixelSkin(parseRecipeResponse(jsonEncode(recipeMap)));
      File('${oldDir.path}/${entry.key}').writeAsBytesSync(o);
      oldFig[entry.key] = await _figure(o);

      setNoiseHueSafe(true);
      final n = await paintPixelSkin(parseRecipeResponse(jsonEncode(recipeMap)));
      File('${newDir.path}/${entry.key}').writeAsBytesSync(n);
      newFig[entry.key] = await _figure(n);

      // 第四版：同色相 + 限色后锁盘颗粒
      setNoisePaletteLocked(true);
      final l = await paintPixelSkin(parseRecipeResponse(jsonEncode(recipeMap)));
      File('${lockedDir.path}/${entry.key}').writeAsBytesSync(l);
      lockedFig[entry.key] = await _figure(l);

      // 第五版：不做自由抖动，只留限色后的锁盘颗粒（干净底 + 刻意的颗粒）
      setNoiseCoverage(0);
      final c = await paintPixelSkin(parseRecipeResponse(jsonEncode(recipeMap)));
      File('build/noise_ab/clean_locked/${entry.key}')
        ..createSync(recursive: true);
      File('build/noise_ab/clean_locked/${entry.key}').writeAsBytesSync(c);
      cleanFig[entry.key] = await _figure(c);
      setNoiseCoverage(null);
      setNoisePaletteLocked(false);
      // ignore: avoid_print
      print('已烘 ${entry.key}');
    }
    setNoiseHueSafe(null);

    const fig = 176; // 16×11
    const figH = 352; // 32×11
    const fa = 160; // 8×20
    const gap = 10;
    const labelH = 8;
    const pad = 14;
    final rows = found.length;
    final imgW = pad * 2 + (fig + gap) * 5 + gap + (fa + gap) * 5;
    final imgH = pad * 2 + rows * (figH + labelH + gap);

    final rec = ui.PictureRecorder();
    final canvas = ui.Canvas(rec);
    canvas.drawRect(
      ui.Rect.fromLTWH(0, 0, imgW.toDouble(), imgH.toDouble()),
      ui.Paint()..color = const ui.Color(0xFFEDEFF3),
    );

    var i = 0;
    for (final file in found.keys) {
      final y0 = (pad + i * (figH + labelH + gap)).toDouble();
      var x = pad.toDouble();
      final cols = [
        baseFig[file]!,
        oldFig[file]!,
        newFig[file]!,
        lockedFig[file]!,
        cleanFig[file]!,
      ];
      for (final im in cols) {
        canvas.drawImageRect(
            im,
            ui.Rect.fromLTWH(0, 0, 16, 32),
            ui.Rect.fromLTWH(x, y0, fig.toDouble(), figH.toDouble()),
            ui.Paint()..filterQuality = ui.FilterQuality.none);
        x += fig + gap;
      }
      x += gap;
      const faceSrc = ui.Rect.fromLTWH(4, 0, 8, 8);
      for (final im in cols) {
        canvas.drawImageRect(im, faceSrc,
            ui.Rect.fromLTWH(x, y0, fa.toDouble(), fa.toDouble()),
            ui.Paint()..filterQuality = ui.FilterQuality.none);
        x += fa + gap;
      }
      i++;
    }

    final pic = rec.endRecording();
    final img = await pic.toImage(imgW.toInt(), imgH.toInt());
    final png = await img.toByteData(format: ui.ImageByteFormat.png);
    img.dispose();
    pic.dispose();
    File('build/noise_hue_ab.png').writeAsBytesSync(png!.buffer.asUint8List());
    // ignore: avoid_print
    print('对照图 → build/noise_hue_ab.png (${imgW.toInt()}x${imgH.toInt()})');
  }, timeout: const Timeout(Duration(minutes: 10)));
}

/// 64×64 图纸 → 16×32 正面小人（标准 MC UV，角色右臂画在屏幕左）。
Future<ui.Image> _figure(Uint8List png) async {
  final codec = await ui.instantiateImageCodec(png);
  final src = (await codec.getNextFrame()).image;
  final data =
      (await src.toByteData(format: ui.ImageByteFormat.rawRgba))!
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

  blit(44, 20, 4, 12, 0, 8); // 右臂
  blit(36, 52, 4, 12, 12, 8); // 左臂
  blit(20, 20, 8, 12, 4, 8); // 身体
  blit(4, 20, 4, 12, 4, 20); // 右腿
  blit(20, 52, 4, 12, 8, 20); // 左腿
  blit(8, 8, 8, 8, 4, 0); // 头

  final completer = <ui.Image>[];
  ui.decodeImageFromPixels(
    out,
    aw,
    ah,
    ui.PixelFormat.rgba8888,
    (im) => completer.add(im),
  );
  while (completer.isEmpty) {
    await Future<void>.delayed(const Duration(milliseconds: 4));
  }
  return completer.first;
}
