// 手写重写版 vs 模型生成版：同一角色的 3D 四视角并排。
//
// 用法：flutter test tools/skin_e2e_compare.dart
// 输入：build/ab/after/preview_3d_<手写名>.png
//       build/e2e/preview_3d_<模型给的名字>.png
// 输出：build/e2e/hand_vs_model.png（总表）
//       build/e2e/hand_vs_model_<名>.png（原尺寸上下对照）
//
// 为什么文件名对不上：模型返回的 recipe.name 是它自己起的（"Coffee Shop
// Barista"），不是我们喂进去的作业名，所以这里显式列映射，不靠猜。
import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

const int _srcW = 1440, _srcH = 360;
const int _cellW = 720, _cellH = 180;
const int _gap = 10;
const int _labelW = 210;
const int _headerH = 44;

/// (显示名, 手写版文件名, 模型版文件名)
const List<List<String>> _pairs = [
  ['Forge Knight', 'Forge_Knight', 'Forge_Knight'],
  ['Barista (apron)', 'Cafe_Barista', 'Coffee_Shop_Barista'],
];

const String _font = 'AbArial';
bool _fontReady = false;

Future<void> _loadFont() async {
  if (_fontReady) return;
  final f = File('C:/Windows/Fonts/arial.ttf');
  if (!f.existsSync()) return;
  final bytes = f.readAsBytesSync();
  final loader = FontLoader(_font)
    ..addFont(Future.value(ByteData.view(bytes.buffer)));
  await loader.load();
  _fontReady = true;
}

ui.Paragraph _para(String text, double size, int color) {
  final b = ui.ParagraphBuilder(ui.ParagraphStyle(
    fontFamily: _font,
    fontSize: size,
    maxLines: 1,
    ellipsis: '\u2026',
  ))
    ..pushStyle(ui.TextStyle(
        color: ui.Color(color), fontSize: size, fontFamily: _font))
    ..addText(text);
  return b.build()..layout(const ui.ParagraphConstraints(width: 2000));
}

Future<ui.Image> _load(String path) async {
  final codec =
      await ui.instantiateImageCodec(File(path).readAsBytesSync());
  return (await codec.getNextFrame()).image;
}

Future<Uint8List> _png(ui.Image img) async {
  final d = await img.toByteData(format: ui.ImageByteFormat.png);
  return d!.buffer.asUint8List();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('手写 vs 模型生成', () async {
    await _loadFont();

    // —— 总表 ——
    final n = _pairs.length;
    final w = _labelW + _cellW * 2 + _gap * 3;
    final h = _headerH + n * (_cellH + _gap) + _gap;
    final rec = ui.PictureRecorder();
    final c = ui.Canvas(rec, ui.Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble()));
    c.drawRect(ui.Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble()),
        ui.Paint()..color = const ui.Color(0xFF14161C));
    c.drawParagraph(_para('HAND-WRITTEN recipe', 15, 0xFF9AA0B0),
        const ui.Offset(_labelW + 6, 14));
    c.drawParagraph(_para('MODEL GENERATED', 15, 0xFFF0D060),
        ui.Offset(_labelW + _cellW + _gap * 2.0 + 6, 14));

    for (var i = 0; i < n; i++) {
      final label = _pairs[i][0];
      final hand = _pairs[i][1], model = _pairs[i][2];
      final y = _headerH + _gap + i * (_cellH + _gap);
      if (i.isEven) {
        c.drawRect(
            ui.Rect.fromLTWH(0, y.toDouble(), w.toDouble(), _cellH - 2.0),
            ui.Paint()..color = const ui.Color(0xFF1A1D24));
      }
      c.drawParagraph(_para(label, 15, 0xFFE8ECF4), ui.Offset(10, y + 12));
      for (var col = 0; col < 2; col++) {
        final path = col == 0
            ? 'build/ab/after/preview_3d_$hand.png'
            : 'build/e2e/preview_3d_$model.png';
        if (!File(path).existsSync()) continue;
        final img = await _load(path);
        final dx = _labelW + col * (_cellW + _gap * 2.0);
        c.drawImageRect(
          img,
          ui.Rect.fromLTWH(0, 0, _srcW.toDouble(), _srcH.toDouble()),
          ui.Rect.fromLTWH(dx.toDouble(), y.toDouble(), _cellW.toDouble(),
              _cellH.toDouble()),
          ui.Paint()..filterQuality = ui.FilterQuality.none,
        );
        img.dispose();
      }
    }
    final out = await _png(await rec.endRecording().toImage(w, h));
    File('build/e2e/hand_vs_model.png').writeAsBytesSync(out);
    // ignore: avoid_print
    print('已写入 build/e2e/hand_vs_model.png（$w×$h）');

    // —— 每个角色原尺寸上下对照 ——
    for (final p in _pairs) {
      final hand = p[1], model = p[2];
      final hp = 'build/ab/after/preview_3d_$hand.png';
      final mp = 'build/e2e/preview_3d_$model.png';
      if (!File(hp).existsSync() || !File(mp).existsSync()) continue;
      final dh = _srcH * 2 + 70;
      final r2 = ui.PictureRecorder();
      final c2 =
          ui.Canvas(r2, ui.Rect.fromLTWH(0, 0, _srcW.toDouble(), dh.toDouble()));
      c2.drawRect(ui.Rect.fromLTWH(0, 0, _srcW.toDouble(), dh.toDouble()),
          ui.Paint()..color = const ui.Color(0xFF14161C));
      c2.drawParagraph(_para('HAND-WRITTEN', 14, 0xFF9AA0B0),
          const ui.Offset(8, 4));
      final a = await _load(hp);
      c2.drawImageRect(a, ui.Rect.fromLTWH(0, 0, 1440, 360),
          const ui.Rect.fromLTWH(0, 26, 1440, 360), ui.Paint());
      c2.drawParagraph(_para('MODEL GENERATED', 14, 0xFFF0D060),
          const ui.Offset(8, 386 + 8));
      final b = await _load(mp);
      c2.drawImageRect(b, ui.Rect.fromLTWH(0, 0, 1440, 360),
          const ui.Rect.fromLTWH(0, 386 + 26, 1440, 360), ui.Paint());
      final o2 = await _png(await r2.endRecording().toImage(_srcW, dh));
      final safe = p[0].replaceAll(RegExp(r'[^\w]+'), '_');
      File('build/e2e/hand_vs_model_$safe.png').writeAsBytesSync(o2);
      a.dispose();
      b.dispose();
      // ignore: avoid_print
      print('已写入 build/e2e/hand_vs_model_$safe.png');
    }
  });
}
