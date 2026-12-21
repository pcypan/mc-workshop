// 重烘前后 12 倍放大细看（3 张）。
// 用法：flutter test tools/skin_rebake_zoom.dart
// 产物：build/skin_rebake_zoom.png
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

const _picks = <String>[
  'dragonball-warrior.png',
  'bubblegum-brawler.png',
  'petal-medic.png',
];

void main() {
  test('重烘前后放大', () async {
    final font = File(r'C:\Windows\Fonts\simhei.ttf').readAsBytesSync();
    await (FontLoader('CliFont')
          ..addFont(Future<ByteData>.value(ByteData.view(font.buffer))))
        .load();

    const fig = 192, figH = 384, gap = 10, labelH = 20, pad = 14;
    final imgW = pad * 2 + _picks.length * (fig * 2 + gap + gap);
    final imgH = pad * 2 + figH + labelH;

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

    for (var i = 0; i < _picks.length; i++) {
      final name = _picks[i];
      final x0 = pad + i * (fig * 2 + gap + gap);
      final ib = await _figure(File(
          '${Platform.environment['SKIN_BEFORE_DIR'] ?? 'build/skin_before_v11020'}/$name')
          .readAsBytesSync());
      final ia =
          await _figure(File('assets/builtin_skins/$name').readAsBytesSync());
      canvas.drawImageRect(ib, ui.Rect.fromLTWH(0, 0, 16, 32),
          ui.Rect.fromLTWH(x0.toDouble(), pad.toDouble(), fig.toDouble(), figH.toDouble()),
          ui.Paint()..filterQuality = ui.FilterQuality.none);
      canvas.drawImageRect(
          ia,
          ui.Rect.fromLTWH(0, 0, 16, 32),
          ui.Rect.fromLTWH((x0 + fig + gap).toDouble(), pad.toDouble(),
              fig.toDouble(), figH.toDouble()),
          ui.Paint()..filterQuality = ui.FilterQuality.none);
      ib.dispose();
      ia.dispose();
      text('$name   左：前   右：后', x0.toDouble(),
          (pad + figH).toDouble(), (fig * 2 + gap).toDouble());
    }

    final pic = rec.endRecording();
    final img = await pic.toImage(imgW.toInt(), imgH.toInt());
    final png = await img.toByteData(format: ui.ImageByteFormat.png);
    img.dispose();
    pic.dispose();
    File('build/skin_rebake_zoom.png')
        .writeAsBytesSync(png!.buffer.asUint8List());
    // ignore: avoid_print
    print('放大对照 → build/skin_rebake_zoom.png');
  }, timeout: const Timeout(Duration(minutes: 5)));
}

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
