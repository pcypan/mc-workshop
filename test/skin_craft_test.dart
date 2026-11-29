import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/launcher/skin_craft_service.dart';
import 'package:mc_localizer_flutter/launcher/skin_service.dart';

/// 生成一张测试用 PNG（[w]×[h]，纯色），用 dart:ui 编码。
Future<Uint8List> _makePng(int w, int h, ui.Color color) async {
  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(recorder);
  canvas.drawRect(
    ui.Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble()),
    ui.Paint()..color = color,
  );
  final img = await recorder.endRecording().toImage(w, h);
  final data = await img.toByteData(format: ui.ImageByteFormat.png);
  return data!.buffer.asUint8List();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('craftCoverCrop', () {
    test('正方形图不裁剪', () {
      final r = craftCoverCrop(128, 128);
      expect(r.x, 0);
      expect(r.y, 0);
      expect(r.side, 128);
    });

    test('横图按高度居中裁剪', () {
      final r = craftCoverCrop(200, 100);
      expect(r.side, 100);
      expect(r.x, 50);
      expect(r.y, 0);
    });

    test('竖图按宽度居中裁剪', () {
      final r = craftCoverCrop(100, 180);
      expect(r.side, 100);
      expect(r.x, 0);
      expect(r.y, 40);
    });

    test('非法尺寸抛错', () {
      expect(() => craftCoverCrop(0, 10), throwsArgumentError);
      expect(() => craftCoverCrop(10, -1), throwsArgumentError);
    });
  });

  group('craftSkinFromImage', () {
    test('三种模式都输出合法 64×64 皮肤 PNG', () async {
      final src = await _makePng(80, 60, const ui.Color(0xFF336699));
      for (final mode in SkinCraftMode.values) {
        final png = await craftSkinFromImage(src, mode);
        final info = validateSkinPng(png);
        expect(info.width, 64);
        expect(info.height, 64);
        expect(png.sublist(0, 8), equals([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]));
      }
    });

    test('head 模式输出 PNG 可再次解码（基础配色正常合成）', () async {
      final src = await _makePng(64, 64, const ui.Color(0xFFFF0000));
      final png = await craftSkinFromImage(src, SkinCraftMode.head);
      final codec = await ui.instantiateImageCodec(png);
      final frame = await codec.getNextFrame();
      // 能解码且尺寸正确，说明贴图合成有效（含基础配色 + 头像区）。
      expect(frame.image.width, 64);
      expect(frame.image.height, 64);
      // head 模式叠加了基础色块，PNG 体积应明显大于纯色拉伸图。
      final plain = await craftSkinFromImage(src, SkinCraftMode.stretch);
      expect(png.length > plain.length, true);
    });
  });
}
