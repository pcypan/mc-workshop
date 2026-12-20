// 临时验收工具：抽 10 个内置皮肤，用**当前绘制器**重画（重置），
// 再和 assets 里现有的 PNG 做 3D 四视角对比（只取正面 0° 与左前 135°）。
//
// 用法（项目根目录）：flutter test tools/ab_builtin10_3d.dart
// 输出：build/ab_builtin10_3d.png      对比大图（上旧 / 下新）
//       build/builtin10_regen/*.png    重画后的 64×64 皮肤（未覆盖 assets）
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

const _viewW = 120;
const _viewH = 440;
const _cellGap = 14;
const _margin = 18;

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

/// 把 4 视角画布裁成前两个视角（0° 正面、135° 左前）。
Uint8List _cropTwoViews(Uint8List four) {
  const total = _viewW * 4;
  final out = Uint8List(_viewW * 2 * _viewH * 4);
  for (var y = 0; y < _viewH; y++) {
    final src = (y * total) * 4;
    final dst = (y * _viewW * 2) * 4;
    out.setRange(dst, dst + _viewW * 2 * 4, four, src);
  }
  return out;
}

void _text(
  ui.Canvas canvas,
  String s,
  double x,
  double y, {
  double size = 12,
  Color color = const Color(0xFF9AA0AE),
  FontWeight weight = FontWeight.w500,
}) {
  final tp = TextPainter(
    text: TextSpan(
      text: s,
      style: TextStyle(
        fontFamily: 'CjkShot',
        fontSize: size,
        color: color,
        fontWeight: weight,
      ),
    ),
    textDirection: TextDirection.ltr,
  )..layout();
  tp.paint(canvas, Offset(x, y));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('10 个内置皮肤：当前绘制器重画 vs 现有 PNG，3D 对比', () async {
    await _loadFont();

    // 配方表：file → recipe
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
        if (e is! Map) continue;
        final file = (e['file'] as String?)?.trim() ?? '';
        if (file.isEmpty || e['recipe'] is! Map) continue;
        recipes[file] = e['recipe'] as Map;
      }
    }

    final manifest = (jsonDecode(
        File('assets/builtin_skins/manifest.json').readAsStringSync()) as List)
        .cast<Map>();

    // 每个题材挑一个，保证 10 张不是一个模子；题材不够再回填。
    const order = [
      'animation-classics',
      'knights-and-warriors',
      'sci-fi-and-tech',
      'manga-legends',
      'super-heroes',
      'game-protagonists',
      'explorers-and-adventurers',
      'casual-and-cozy',
    ];
    final picked = <Map>[];
    final used = <String>{};
    for (final cat in order) {
      for (final it in manifest) {
        final file = (it['file'] as String?) ?? '';
        if (it['category'] != cat || used.contains(file)) continue;
        if (!recipes.containsKey(file)) continue;
        picked.add(it);
        used.add(file);
        break;
      }
    }
    for (final it in manifest) {
      if (picked.length >= 10) break;
      final file = (it['file'] as String?) ?? '';
      if (used.contains(file) || !recipes.containsKey(file)) continue;
      picked.add(it);
      used.add(file);
    }
    expect(picked.length, 10, reason: '内置皮肤与配方没对上，只凑到 ${picked.length} 个');

    final regenDir = Directory('build/builtin10_regen')
      ..createSync(recursive: true);

    // 每格：旧（2 视角，上）+ 新（2 视角，下）+ 名称
    const cellW = _viewW * 2;
    final blockH = _viewH.toDouble();
    final cellH = 14 + blockH + 6 + blockH + 10 + 20;
    const perRow = 5;
    const rows = 2;
    final width = _margin * 2 + cellW * perRow + _cellGap * (perRow - 1);
    final height = (34 + rows * cellH + _margin).round();

    final rec = ui.PictureRecorder();
    final canvas = ui.Canvas(rec,
        Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()));
    canvas.drawRect(Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
        ui.Paint()..color = const Color(0xFF14161C));
    _text(canvas, '上：内置皮肤现有 PNG（旧）    下：当前绘制器重画（新）    '
        '视角 0° + 135°，正交投影',
        _margin.toDouble(), 10,
        size: 13, color: const Color(0xFFC8CEDA), weight: FontWeight.w600);

    for (var i = 0; i < picked.length; i++) {
      final it = picked[i];
      final file = it['file'] as String;
      final name = (it['name'] as String?) ?? file;

      // 旧：assets 里的成品 PNG
      final oldPng = File('assets/builtin_skins/$file').readAsBytesSync();
      final oldRgba = (await decodePngToRgba(oldPng)).rgba;

      // 新：当前绘制器重画（与生产链路同一套规范化）
      final recipe = normalizeRenderFields(
        parseRecipeResponse(jsonEncode(recipes[file]!)),
      );
      final newPng = await paintPixelSkin(recipe);
      File('${regenDir.path}/$file').writeAsBytesSync(newPng);
      final newRgba = (await decodePngToRgba(newPng)).rgba;

      final oldViews = _cropTwoViews(renderOrthographic(oldRgba, _viewW, _viewH));
      final newViews = _cropTwoViews(renderOrthographic(newRgba, _viewW, _viewH));
      final oldImg = await _toImage(oldViews, cellW, _viewH);
      final newImg = await _toImage(newViews, cellW, _viewH);

      final col = i % perRow;
      final row = i ~/ perRow;
      final x = (_margin + col * (cellW + _cellGap)).toDouble();
      final y = 34.0 + row * cellH;

      _text(canvas, '旧', x + 2, y, size: 11, color: const Color(0xFF6E7686));
      canvas.drawImage(oldImg, Offset(x, y + 14), ui.Paint());
      _text(canvas, '新', x + 2.0, y + 14 + blockH,
          size: 11, color: const Color(0xFF6E7686));
      canvas.drawImage(newImg, Offset(x, y + 14 + blockH + 6), ui.Paint());
      canvas.drawRect(
        Rect.fromLTWH(x.toDouble(), y + 14 + blockH - 0.5, cellW.toDouble(), 1),
        ui.Paint()..color = const Color(0xFF2A2E38),
      );
      _text(canvas, name, x.toDouble(), y + cellH - 22,
          size: 12, color: const Color(0xFFD6DCE8));
    }

    final img = await rec.endRecording().toImage(width, height);
    final png = await img.toByteData(format: ui.ImageByteFormat.png);
    File('build/ab_builtin10_3d.png')
        .writeAsBytesSync(png!.buffer.asUint8List());

    // ignore: avoid_print
    print('PICKED: ${picked.map((e) => e['name']).join(' | ')}');
    // ignore: avoid_print
    print('SHEET: build/ab_builtin10_3d.png ${width}x$height');
  });
}
