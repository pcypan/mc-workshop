// 临时验收工具（放大版）：4 个内置皮肤，旧 PNG vs 当前绘制器重画，2× 放大只看头+躯干。
// 用法：flutter test tools/ab_builtin10_zoom.dart
// 输出：build/ab_builtin10_zoom.png
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show FontLoader;
import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/recipe_generator.dart';
import 'package:mc_localizer_flutter/core/skin_recipe.dart';
import 'package:mc_localizer_flutter/launcher/pixel_skin_painter.dart';
import 'package:mc_localizer_flutter/launcher/skin_turnaround.dart'
    show decodePngToRgba;

import 'skin_3d_preview.dart' show renderOrthographic;

const _viewW = 240;
const _viewH = 920;
const _cropH = 640; // 只留头 + 躯干
const _gap = 16;
const _margin = 18;
const _nameH = 24;

const _pick = [
  'astro-boy-frame.png',
  'abyssal-pact-knight.png',
  'abyss-diver.png',
  'bubblegum-brawler.png',
];

Future<void> _loadFont() async {
  for (final path in const [
    r'C:\Windows\Fonts\simhei.ttf',
    r'C:\Windows\Fonts\msyh.ttc',
  ]) {
    final f = File(path);
    if (!f.existsSync()) continue;
    final loader = FontLoader('CjkShot');
    loader.addFont(Future.value(f.readAsBytesSync().buffer.asByteData()));
    await loader.load();
    break;
  }
}

Future<ui.Image> _toImage(Uint8List rgba, int w, int h) {
  final c = Completer<ui.Image>();
  ui.decodeImageFromPixels(rgba, w, h, ui.PixelFormat.rgba8888, c.complete);
  return c.future;
}

/// 从 4 视角画布裁出前两个视角的顶部 [_cropH] 行。
Uint8List _cropTop(Uint8List four) {
  const total = _viewW * 4;
  final out = Uint8List(_viewW * 2 * _cropH * 4);
  for (var y = 0; y < _cropH; y++) {
    final src = (y * total) * 4;
    final dst = (y * _viewW * 2) * 4;
    out.setRange(dst, dst + _viewW * 2 * 4, four, src);
  }
  return out;
}

void _text(ui.Canvas canvas, String s, double x, double y,
    {double size = 12,
    Color color = const Color(0xFF9AA0AE),
    FontWeight weight = FontWeight.w500}) {
  final tp = TextPainter(
    text: TextSpan(
      text: s,
      style: TextStyle(
          fontFamily: 'CjkShot',
          fontSize: size,
          color: color,
          fontWeight: weight),
    ),
    textDirection: TextDirection.ltr,
  )..layout();
  tp.paint(canvas, Offset(x, y));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('4 个内置皮肤 2× 放大：旧 vs 新', () async {
    await _loadFont();

    final recipes = <String, Map>{};
    for (final name in const [
      'builtin_recipes',
      'demo_recipes',
      'character_recipes',
      'replacement_recipes',
      'daily_recipes',
    ]) {
      final f = File('tools/$name.json');
      if (!f.existsSync()) continue;
      for (final e in (jsonDecode(f.readAsStringSync()) as List)) {
        if (e is! Map || e['recipe'] is! Map) continue;
        final file = (e['file'] as String?)?.trim() ?? '';
        if (file.isEmpty) continue;
        recipes[file] = e['recipe'] as Map;
      }
    }

    const blockW = _viewW * 2;
    const perRow = 2;
    const rows = 2;
    final width = _margin * 2 + (blockW * 2 + _gap) * perRow + _gap;
    final height = 30 + rows * (_cropH + _nameH + _gap) + _margin;

    final rec = ui.PictureRecorder();
    final canvas = ui.Canvas(rec,
        Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()));
    canvas.drawRect(Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
        ui.Paint()..color = const Color(0xFF14161C));
    _text(canvas, '每格左：现有 PNG（旧）    右：当前绘制器重画（新）    2× 放大，只看头+躯干',
        _margin.toDouble(), 8,
        size: 13, color: const Color(0xFFC8CEDA), weight: FontWeight.w600);

    for (var i = 0; i < _pick.length; i++) {
      final file = _pick[i];
      final oldPng = File('assets/builtin_skins/$file').readAsBytesSync();
      final oldRgba = (await decodePngToRgba(oldPng)).rgba;
      final recipe =
          normalizeRenderFields(parseRecipeResponse(jsonEncode(recipes[file]!)));
      final newPng = await paintPixelSkin(recipe);
      final newRgba = (await decodePngToRgba(newPng)).rgba;

      final oldImg = await _toImage(
          _cropTop(renderOrthographic(oldRgba, _viewW, _viewH)), blockW, _cropH);
      final newImg = await _toImage(
          _cropTop(renderOrthographic(newRgba, _viewW, _viewH)), blockW, _cropH);

      final col = i % perRow;
      final row = i ~/ perRow;
      final x = (_margin + col * (blockW * 2 + _gap * 2)).toDouble();
      final y = (30 + row * (_cropH + _nameH + _gap)).toDouble();
      canvas.drawImage(oldImg, Offset(x, y), ui.Paint());
      canvas.drawImage(newImg, Offset(x + blockW + _gap, y), ui.Paint());
      _text(canvas, '旧', x + 2, y + 2, size: 11, color: const Color(0xFF6E7686));
      _text(canvas, '新', x + blockW + _gap + 2, y + 2,
          size: 11, color: const Color(0xFF6E7686));
      _text(canvas, file.replaceAll('.png', ''), x, y + _cropH + 4,
          size: 12, color: const Color(0xFFD6DCE8));
    }

    final img = await rec.endRecording().toImage(width, height);
    final png = await img.toByteData(format: ui.ImageByteFormat.png);
    File('build/ab_builtin10_zoom.png')
        .writeAsBytesSync(png!.buffer.asUint8List());
    // ignore: avoid_print
    print('ZOOM: build/ab_builtin10_zoom.png ${width}x$height');
  });
}
