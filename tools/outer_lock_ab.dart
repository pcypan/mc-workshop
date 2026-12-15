// 同一份配方，三种渲染开关，看"配额到底吃掉了什么"。
//
//   A 原始（按时长配额：外层 55% 删、露肤 30% 全包、25% 不外画帽子、明暗 hash 压暗）
//   B lockTone（只关明暗配额）
//   C lockTone + lockOuter（参考图模式：配额全让位）
//
// 用法：$env:SRC='build\skin_ref\ultraman_refined.json'; $env:OUT='build\skin_ref\ab_outer.png'
//      flutter test tools\outer_lock_ab.dart
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/skin_recipe.dart';
import 'package:mc_localizer_flutter/launcher/pixel_skin_painter.dart';

void main() {
  test('同一配方 A/B/C 三态', () async {
    final src = Platform.environment['SRC'] ?? 'build/skin_ref/ultraman_refined.json';
    final out = Platform.environment['OUT'] ?? 'build/skin_ref/ab_outer.png';
    final recipe = SkinRecipe.fromJson(
        jsonDecode(File(src).readAsStringSync()) as Map<String, dynamic>);

    final a = await paintPixelSkin(recipe);
    final b = await paintPixelSkin(recipe, lockTone: true);
    final c = await paintPixelSkin(recipe, lockTone: true, lockOuter: true);

    const scale = 8;
    const side = 64 * scale;
    final imgs = <ui.Image>[];
    for (final bytes in [a, b, c]) {
      final codec = await ui.instantiateImageCodec(bytes,
          targetWidth: side, targetHeight: side);
      final f = await codec.getNextFrame();
      imgs.add(f.image);
    }
    final rec = ui.PictureRecorder();
    final canvas = Canvas(rec);
    for (var i = 0; i < imgs.length; i++) {
      canvas.drawImage(imgs[i], Offset(side * i + 0.0, 0), Paint());
    }
    final pic = rec.endRecording();
    final img = await pic.toImage(side * imgs.length, side);
    final data = await img.toByteData(format: ui.ImageByteFormat.png);
    File(out).writeAsBytesSync(Uint8List.view(data!.buffer));
    // ignore: avoid_print
    print('wrote $out');
  }, timeout: const Timeout(Duration(minutes: 3)));
}