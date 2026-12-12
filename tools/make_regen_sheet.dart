/// 把重生成的 96 张皮肤拼成一张联系表，便于一眼验收整体画风。
///
/// 用法：flutter test tools/make_regen_sheet.dart
/// 产物：build/regen/sheet.png（12 列 × 8 行，每格 128px）
library;

import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('生成重生成联系表', () async {
    final dir = Directory('assets/builtin_skins');
    final files = dir
        .listSync()
        .whereType<File>()
        .where((f) => f.path.endsWith('.png'))
        .where((f) => !f.path.contains('_cape'))
        .where((f) => !f.path.split(RegExp(r'[\\/]')).last.startsWith('hot-'))
        .where((f) => !f.path.contains('manifest'))
        .toList()
      ..sort((a, b) => a.path.compareTo(b.path));
    expect(files.length, 100);

    const cols = 10;
    const cell = 128;
    const gap = 6;
    final rows = (files.length + cols - 1) ~/ cols;
    final w = cols * cell + (cols + 1) * gap;
    final h = rows * cell + (rows + 1) * gap;

    final rec = ui.PictureRecorder();
    final c = ui.Canvas(rec);
    c.drawRect(
      ui.Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble()),
      ui.Paint()..color = const ui.Color(0xFF1B1D24),
    );

    for (var i = 0; i < files.length; i++) {
      final bytes = files[i].readAsBytesSync();
      final codec = await ui.instantiateImageCodec(bytes);
      final img = (await codec.getNextFrame()).image;
      final x = gap + (i % cols) * (cell + gap);
      final y = gap + (i ~/ cols) * (cell + gap);
      final dst = ui.Rect.fromLTWH(
        x.toDouble(),
        y.toDouble(),
        cell.toDouble(),
        cell.toDouble(),
      );
      c.drawImageRect(
        img,
        ui.Rect.fromLTWH(0, 0, img.width.toDouble(), img.height.toDouble()),
        dst,
        ui.Paint()..filterQuality = ui.FilterQuality.none,
      );
    }

    final pic = rec.endRecording();
    final out = await pic.toImage(w, h);
    final data = await out.toByteData(format: ui.ImageByteFormat.png);
    Directory('build/regen').createSync(recursive: true);
    File('build/regen/sheet.png')
        .writeAsBytesSync(data!.buffer.asUint8List());
    // ignore: avoid_print
    print('sheet.png  ${w}x$h  共 ${files.length} 张');
  }, timeout: const Timeout(Duration(minutes: 10)));
}
