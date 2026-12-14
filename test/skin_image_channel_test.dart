import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/skin_image_channel.dart';

/// 画一张竖向分带的测试图并编码成 PNG。
Future<Uint8List> _bandPng(
  int w,
  int h,
  List<(int, int, int)> bands,
) async {
  final rec = ui.PictureRecorder();
  final canvas = ui.Canvas(rec, ui.Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble()));
  final bandH = h / bands.length;
  for (var i = 0; i < bands.length; i++) {
    final (r, g, b) = bands[i];
    canvas.drawRect(
      ui.Rect.fromLTWH(0, i * bandH, w.toDouble(), bandH),
      ui.Paint()..color = ui.Color.fromARGB(255, r, g, b),
    );
  }
  final img = await rec.endRecording().toImage(w, h);
  final bd = await img.toByteData(format: ui.ImageByteFormat.png);
  return bd!.buffer.asUint8List();
}

(int, int, int) _parseHex(String hex) {
  final s = hex.replaceFirst('#', '');
  return (
    int.parse(s.substring(0, 2), radix: 16),
    int.parse(s.substring(2, 4), radix: 16),
    int.parse(s.substring(4, 6), radix: 16),
  );
}

int _dist(String a, String b) {
  final (r1, g1, b1) = _parseHex(a);
  final (r2, g2, b2) = _parseHex(b);
  return (r1 - r2).abs() + (g1 - g2).abs() + (b1 - b2).abs();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('采样出角色主色，并把白底过滤掉', () async {
    final png = await _bandPng(96, 96, [
      (200, 30, 30), // 红：主体
      (30, 95, 200), // 蓝：副色
      (255, 255, 255), // 白底：必须被丢掉
    ]);
    final p = await paletteFromPng(png);
    expect(p, isNotNull);
    expect(p!.isEmpty, isFalse);
    expect(p.width, 96);
    expect(p.height, 96);
    // 主色按占比排序，红在前。
    expect(_dist(p.swatches.first, '#C81E1E') < 60, isTrue,
        reason: '首个主色应接近红，实际 ${p.swatches}');
    expect(p.swatches.any((s) => _dist(s, '#1E5FC8') < 60), isTrue,
        reason: '应含有蓝色，实际 ${p.swatches}');
    expect(p.swatches.any((s) => _dist(s, '#FFFFFF') < 30), isFalse,
        reason: '白底不该进入配色，实际 ${p.swatches}');
  });

  test('纯白图没有可用配色，返回 null', () async {
    final png = await _bandPng(64, 64, [(255, 255, 255)]);
    expect(await paletteFromPng(png), isNull);
  });

  test('空字节与坏数据都返回 null，不抛异常', () async {
    expect(await paletteFromPng(Uint8List(0)), isNull);
    expect(await paletteFromPng(Uint8List.fromList([1, 2, 3, 4, 5])), isNull);
  });

  test('配色约束句带全部 hex，且是英文', () async {
    const p = SkinImagePalette(
      swatches: ['#B3151C', '#D4A017'],
      width: 8,
      height: 8,
    );
    final clause = p.toPromptClause();
    expect(clause, contains('#B3151C'));
    expect(clause, contains('#D4A017'));
    expect(RegExp(r'[\u4e00-\u9fa5]').hasMatch(clause), isFalse);
  });
}
