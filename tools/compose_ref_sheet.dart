// 拼图工具（不属于产品代码）：把「参考照片」和「生成的皮肤立绘」并排拼成一张
// 对照图，单纯为了人工验收，不参与构建。
//
// 用法：flutter test tools\compose_ref_sheet.dart
// 输出：build\skin_ref\ref_sheet.png
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

Future<ui.Image> _decode(String path, {int? h, int? w}) async {
  final codec = await ui.instantiateImageCodec(
    File(path).readAsBytesSync(),
    targetHeight: h,
    targetWidth: w,
  );
  final f = await codec.getNextFrame();
  return f.image;
}

void main() {
  test('reference vs skin sheet', () async {
    const rowH = 600;
    const gap = 16;
    final rows = <List<String>>[
      ['build/probe_cos2.jpg', 'build/skin_ref/figure_ultraman.png'],
      ['build/probe_cos1.jpg', 'build/skin_ref/figure_beatrix.png'],
    ];
    final imgs = <ui.Image>[];
    for (final row in rows) {
      for (final p in row) {
        if (!File(p).existsSync()) fail('缺少 $p');
        imgs.add(await _decode(p, h: rowH));
      }
    }
    var maxW = 0;
    for (final img in imgs) {
      maxW = img.width > maxW ? img.width : maxW;
    }
    final cellW = maxW + gap;
    final totalW = cellW * 2 + gap;
    final totalH = (rowH + gap) * rows.length + gap;
    final rec = ui.PictureRecorder();
    final canvas = Canvas(rec);
    canvas.drawRect(
      Rect.fromLTWH(0, 0, totalW.toDouble(), totalH.toDouble()),
      Paint()..color = const Color(0xFFFFFFFF),
    );
    for (var r = 0; r < rows.length; r++) {
      for (var c = 0; c < 2; c++) {
        final img = imgs[r * 2 + c];
        final x = gap + c * cellW + (maxW - img.width) / 2;
        final y = gap + r * (rowH + gap) + (rowH - img.height) / 2;
        canvas.drawImage(img, Offset(x.toDouble(), y.toDouble()), Paint());
      }
    }
    final pic = rec.endRecording();
    final out = await pic.toImage(totalW, totalH);
    final data = await out.toByteData(format: ui.ImageByteFormat.png);
    final path = 'build/skin_ref/ref_sheet.png';
    File(path).writeAsBytesSync(Uint8List.view(data!.buffer));
    // ignore: avoid_print
    print('wrote $path ($totalW x $totalH)');
  }, timeout: const Timeout(Duration(minutes: 3)));
}