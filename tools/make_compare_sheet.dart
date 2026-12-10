// 生成 50 张重绘结果的对照图（旧 | 新），供人工目视检查。
//
// 输出：D:/MCWorkshop/_skin_compare_50.png
// 每个样本一列：左边旧图、右边新图，下方标名字。
//
// 用法：flutter test tools/make_compare_sheet.dart
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';

String _beforeDir() {
  final root = Directory('D:/MCWorkshop');
  final cands = root
      .listSync()
      .whereType<Directory>()
      .where((d) => d.path.contains('_skin_before_50_'))
      .toList()
    ..sort((a, b) => b.path.compareTo(a.path));
  return cands.first.path;
}

void main() {
  test('画出新旧对照图', () async {
    final before = _beforeDir();
    final sel = jsonDecode(File('tools/_subset_50.json').readAsStringSync()) as List;

    // 每格缩放后的尺寸：皮肤 64×64 放大到 96×96，两图并排 = 192 宽。
    const cellW = 96, gap = 8, cols = 10;
    const rows = 5;
    const labelH = 14;
    const pad = 8;
    final imgW = cols * (cellW * 2 + gap) + pad * 2;
    final imgH = rows * (cellW + labelH + gap) + pad * 2;

    final rec = ui.PictureRecorder();
    final canvas = ui.Canvas(rec);
    // 深灰底，皮肤边缘看得清。
    canvas.drawRect(
      ui.Rect.fromLTWH(0, 0, imgW.toDouble(), imgH.toDouble()),
      ui.Paint()..color = const ui.Color(0xFF202024),
    );

    var i = 0;
    for (final raw in sel) {
      if (i >= cols * rows) break;
      final e = Map<String, dynamic>.from(raw as Map);
      final file = e['file'] as String;
      final name = e['name'] as String;
      final col = i % cols, row = i ~/ cols;
      final x0 = pad + col * (cellW * 2 + gap);
      final y0 = pad + row * (cellW + labelH + gap);

      // 旧图
      final ob = File('$before/$file');
      if (ob.existsSync()) {
        final im = await _load(ob.readAsBytesSync());
        canvas.drawImageRect(
          im,
          ui.Rect.fromLTWH(0, 0, im.width.toDouble(), im.height.toDouble()),
          ui.Rect.fromLTWH(x0.toDouble(), y0.toDouble(), cellW.toDouble(), cellW.toDouble()),
          ui.Paint()..filterQuality = ui.FilterQuality.none,
        );
        im.dispose();
      }
      // 新图
      final na = File('assets/builtin_skins/$file');
      if (na.existsSync()) {
        final im = await _load(na.readAsBytesSync());
        canvas.drawImageRect(
          im,
          ui.Rect.fromLTWH(0, 0, im.width.toDouble(), im.height.toDouble()),
          ui.Rect.fromLTWH(
            (x0 + cellW).toDouble(),
            y0.toDouble(),
            cellW.toDouble(),
            cellW.toDouble(),
          ),
          ui.Paint()..filterQuality = ui.FilterQuality.none,
        );
        im.dispose();
      }

      // 序号标签（用简单图形代替文字，避免依赖字体）。
      final tp = ui.ParagraphBuilder(ui.ParagraphStyle(fontSize: 9))
        ..pushStyle(ui.TextStyle(color: const ui.Color(0xFFCCCCCC)))
        ..addText('${i + 1} ${name.split(' · ').last}');
      final para = tp.build()
        ..layout(ui.ParagraphConstraints(width: cellW * 2.0));
      canvas.drawParagraph(
        para,
        ui.Offset(x0.toDouble(), (y0 + cellW).toDouble()),
      );
      i++;
    }

    final pic = rec.endRecording();
    final img = await pic.toImage(imgW, imgH);
    final png = await img.toByteData(format: ui.ImageByteFormat.png);
    img.dispose();
    pic.dispose();

    final out = File('D:/MCWorkshop/_skin_compare_50.png');
    out.writeAsBytesSync(png!.buffer.asUint8List());
    // ignore: avoid_print
    print('对照图已生成：${out.path}（${imgW}x$imgH，每格左旧右新）');
  }, timeout: const Timeout(Duration(minutes: 10)));
}

Future<ui.Image> _load(List<int> bytes) async {
  final codec = await ui.instantiateImageCodec(
    Uint8List.fromList(bytes),
  );
  final f = await codec.getNextFrame();
  return f.image;
}
