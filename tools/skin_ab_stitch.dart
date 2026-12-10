// 把 build/ab/{before,after}/preview_3d_<角色>.png 拼成一张前后对照大表。
//
// 用法（在项目根目录执行）：
//   flutter test tools/skin_ab_stitch.dart
//
// 输入：build/ab/notes.json（角色顺序与重写要点）+ 两个目录里的单角色四视角图
// 输出：build/ab/ab_sheet.png（10 行 × 2 列，左 before 右 after）
//       build/ab/ab_detail_<名>.png（3 个代表角色的原尺寸对照）
//
// 为什么用 Dart 拼而不是 PIL：本机 PIL 处理多张 RGBA 大图会段错误（之前踩过），
// 而 dart:ui 的 drawImageRect 加 FilterQuality.none 正好也是我们想要的
// 「最近邻缩放」——像素画缩放绝不能插值，否则硬边糊成渐变。
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

const String _dir = 'build/ab';
const int _srcW = 1440; // 单角色四视角原图宽（4 × 360）
const int _srcH = 360;
const int _cellW = 720; // 缩放后宽度（每个视角 180）
const int _cellH = 180;
const int _gap = 10;
const int _labelW = 210; // 左侧角色名列宽
const int _headerH = 44;

/// 需要额外出原尺寸对照（看得清部件细节）的代表角色。
const List<String> _detailNames = [
  'Forge Knight',
  'Scarlet Merc',
  'Shadow Village Shinobi',
  'Cherry Schoolgirl',
];

Future<ui.Image> _load(String path) async {
  final bytes = File(path).readAsBytesSync();
  final codec = await ui.instantiateImageCodec(bytes);
  final frame = await codec.getNextFrame();
  return frame.image;
}

Future<Uint8List> _png(ui.Image img) async {
  final data = await img.toByteData(format: ui.ImageByteFormat.png);
  return data!.buffer.asUint8List();
}

/// 画一行文字（左上角对齐）。
///
/// **必须显式加载系统字体**：`flutter test` 里没有 app 的字体清单，默认
/// Paragraph 会退化成「一个字符一个方块」的豆腐串（第一版对照表就全糊成
/// 方块，等于没有标签）。直接读 Windows 自带的 arial.ttf 注册成族名。
ui.Paragraph _para(String text, double size, int color, double maxW) {
  final b = ui.ParagraphBuilder(ui.ParagraphStyle(
    fontFamily: _fontFamily,
    fontSize: size,
    maxLines: 1,
    ellipsis: '\u2026',
  ))
    ..pushStyle(ui.TextStyle(
        color: ui.Color(color), fontSize: size, fontFamily: _fontFamily))
    ..addText(text);
  final p = b.build()..layout(const ui.ParagraphConstraints(width: 2000));
  return p;
}

const String _fontFamily = 'AbArial';
bool _fontReady = false;

Future<void> _loadFont() async {
  if (_fontReady) return;
  final f = File('C:/Windows/Fonts/arial.ttf');
  if (!f.existsSync()) return;
  final bytes = f.readAsBytesSync();
  final loader = FontLoader(_fontFamily)
    ..addFont(Future.value(ByteData.view(bytes.buffer)));
  await loader.load();
  _fontReady = true;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('拼前后对照表', () async {
    await _loadFont();
    final notes = (jsonDecode(File('$_dir/notes.json').readAsStringSync())
            as List<dynamic>)
        .cast<Map>();
    final n = notes.length;

    final rowsH = n * (_cellH + _gap);
    final w = _labelW + _cellW * 2 + _gap * 3;
    final h = _headerH + rowsH + _gap;

    final rec = ui.PictureRecorder();
    final c = ui.Canvas(rec, ui.Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble()));
    c.drawRect(
        ui.Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble()),
        ui.Paint()..color = const ui.Color(0xFF14161C));

    // 列头
    c.drawParagraph(_para('BEFORE  (outline / open)', 15, 0xFF9AA0B0, 0),
        const ui.Offset(_labelW + 6, 14));
    c.drawParagraph(
        _para('AFTER  (panel + parts)', 15, 0xFFF0D060, 0),
        ui.Offset(_labelW + _cellW + _gap * 2.0 + 6, 14));

    for (var i = 0; i < n; i++) {
      final name = notes[i]['name'] as String;
      final safe = name.replaceAll(RegExp(r'[^\w\u4e00-\u9fa5]+'), '_');
      final y = _headerH + _gap + i * (_cellH + _gap);

      // 交替行底色，边界不清时靠这个对齐
      if (i.isEven) {
        c.drawRect(
            ui.Rect.fromLTWH(0, y.toDouble(), w.toDouble(), _cellH - 2.0),
            ui.Paint()..color = const ui.Color(0xFF1A1D24));
      }

      final bp = _para(name, 15, 0xFFE8ECF4, 0);
      c.drawParagraph(bp, ui.Offset(10, y + 8));
      final why = (notes[i]['why'] as String);
      c.drawParagraph(_para(why, 12, 0xFF878E9A, 0),
          ui.Offset(10, y + 30 + bp.height / 2));

      for (var col = 0; col < 2; col++) {
        final sub = col == 0 ? 'before' : 'after';
        final img = await _load('$_dir/$sub/preview_3d_$safe.png');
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
    File('$_dir/ab_sheet.png').writeAsBytesSync(out);
    // ignore: avoid_print
    print('已写入 $_dir/ab_sheet.png（$w×$h，$n 个角色）');

    // 代表角色：原尺寸上下对照（每格 360，细节看得清）
    for (final name in _detailNames) {
      if (!notes.any((m) => m['name'] == name)) continue;
      final safe = name.replaceAll(RegExp(r'[^\w\u4e00-\u9fa5]+'), '_');
      final dw = _srcW, dh = _srcH * 2 + _gap + 30;
      final r2 = ui.PictureRecorder();
      final c2 = ui.Canvas(
          r2, ui.Rect.fromLTWH(0, 0, dw.toDouble(), dh.toDouble()));
      c2.drawRect(
          ui.Rect.fromLTWH(0, 0, dw.toDouble(), dh.toDouble()),
          ui.Paint()..color = const ui.Color(0xFF14161C));
      c2.drawParagraph(_para('BEFORE', 14, 0xFF9AA0B0, 0), const ui.Offset(8, 4));
      final bimg = await _load('$_dir/before/preview_3d_$safe.png');
      c2.drawImageRect(bimg, ui.Rect.fromLTWH(0, 0, 1440, 360),
          const ui.Rect.fromLTWH(0, 24, 1440, 360), ui.Paint());
      c2.drawParagraph(_para('AFTER  panel + parts', 14, 0xFFF0D060, 0),
          ui.Offset(8, 360 + 24 + 6));
      final aimg = await _load('$_dir/after/preview_3d_$safe.png');
      c2.drawImageRect(aimg, ui.Rect.fromLTWH(0, 0, 1440, 360),
          ui.Rect.fromLTWH(0, 360 + 30 + 24, 1440, 360), ui.Paint());
      final o2 = await _png(await r2.endRecording().toImage(dw, dh));
      File('$_dir/ab_detail_$safe.png').writeAsBytesSync(o2);
      bimg.dispose();
      aimg.dispose();
      // ignore: avoid_print
      print('已写入 $_dir/ab_detail_$safe.png');
    }
  });
}
