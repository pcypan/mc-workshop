// 重烘前后的对照图（v1.10.20：限色前自由抖动 → 限色后锁盘颗粒）。
//
// 左「前」右「后」，6 倍放大，按用户皮肤库里的前 12 张出一张总览图。
// 用法：flutter test tools/skin_rebake_sheet.dart
// 产物：build/skin_rebake_before_after.png
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

const _picks = <String>[
  'astro-boy-frame.png',
  'bikini-bottom-frycook.png',
  'bubblegum-brawler.png',
  'digital-partner.png',
  'dragonball-warrior.png',
  'leaf-village-sprinter.png',
  'marshmallow-doc.png',
  'paperbag-jester.png',
  'patchwork-pal.png',
  'peanut-gang-striker.png',
  'pickle-prankster.png',
  'skate-pop.png',
];

void main() {
  test('重烘前后对照', () async {
    final font = File(r'C:\Windows\Fonts\simhei.ttf').readAsBytesSync();
    final loader = FontLoader('CliFont')
      ..addFont(Future<ByteData>.value(ByteData.view(font.buffer)));
    await loader.load();

    final before = Directory(
        Platform.environment['SKIN_BEFORE_DIR'] ?? 'build/skin_before_v11020');
    final after = Directory('assets/builtin_skins');

    const fig = 96; // 16×6
    const figH = 192; // 32×6
    const innerGap = 4;
    const pairGap = 22;
    const labelH = 22;
    const rowGap = 26;
    const pad = 16;
    const perRow = 4;

    final rows = (_picks.length + perRow - 1) ~/ perRow;
    final pairW = fig * 2 + innerGap;
    final imgW = pad * 2 + perRow * pairW + (perRow - 1) * pairGap;
    final imgH = pad * 2 + rows * (figH + labelH) + (rows - 1) * rowGap;

    final rec = ui.PictureRecorder();
    final canvas = ui.Canvas(rec);
    canvas.drawRect(
      ui.Rect.fromLTWH(0, 0, imgW.toDouble(), imgH.toDouble()),
      ui.Paint()..color = const ui.Color(0xFFF1F3F6),
    );

    void text(String s, double x, double y, double w, {double size = 11}) {
      final pb = ui.ParagraphBuilder(ui.ParagraphStyle(
        fontFamily: 'CliFont',
        fontSize: size,
        textAlign: ui.TextAlign.center,
      ))
        ..pushStyle(ui.TextStyle(color: const ui.Color(0xFF3A3D42)))
        ..addText(s);
      final p = pb.build()
        ..layout(ui.ParagraphConstraints(width: w));
      canvas.drawParagraph(p, ui.Offset(x, y));
    }

    for (var i = 0; i < _picks.length; i++) {
      final name = _picks[i];
      final col = i % perRow, row = i ~/ perRow;
      final x0 = pad + col * (pairW + pairGap);
      final y0 = pad + row * (figH + labelH + rowGap);

      final fb = File('${before.path}/$name');
      final fa = File('${after.path}/$name');
      if (!fb.existsSync() || !fa.existsSync()) continue;

      final ib = await _figure(fb.readAsBytesSync());
      final ia = await _figure(fa.readAsBytesSync());
      canvas.drawImageRect(ib, ui.Rect.fromLTWH(0, 0, 16, 32),
          ui.Rect.fromLTWH(x0.toDouble(), y0.toDouble(), fig.toDouble(), figH.toDouble()),
          ui.Paint()..filterQuality = ui.FilterQuality.none);
      canvas.drawImageRect(ib, ui.Rect.fromLTWH(0, 0, 16, 32),
          ui.Rect.fromLTWH(x0.toDouble(), y0.toDouble(), fig.toDouble(), figH.toDouble()),
          ui.Paint()..filterQuality = ui.FilterQuality.none);
      canvas.drawImageRect(
          ia,
          ui.Rect.fromLTWH(0, 0, 16, 32),
          ui.Rect.fromLTWH((x0 + fig + innerGap).toDouble(), y0.toDouble(),
              fig.toDouble(), figH.toDouble()),
          ui.Paint()..filterQuality = ui.FilterQuality.none);
      ib.dispose();
      ia.dispose();

      text(name.replaceAll('.png', ''), x0.toDouble(),
          (y0 + figH).toDouble(), pairW.toDouble());
    }

    final pic = rec.endRecording();
    final img = await pic.toImage(imgW.toInt(), imgH.toInt());
    final png = await img.toByteData(format: ui.ImageByteFormat.png);
    img.dispose();
    pic.dispose();
    File('build/skin_rebake_before_after.png')
        .writeAsBytesSync(png!.buffer.asUint8List());
    // ignore: avoid_print
    print('对照图 → build/skin_rebake_before_after.png (${imgW.toInt()}x${imgH.toInt()})');
  }, timeout: const Timeout(Duration(minutes: 10)));
}

Future<ui.Image> _figure(Uint8List png) async {
  final codec = await ui.instantiateImageCodec(png);
  final src = (await codec.getNextFrame()).image;
  final data =
      (await src.toByteData(format: ui.ImageByteFormat.rawRgba))!.buffer.asUint8List();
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
