import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui' show Color;

import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/launcher/skin_preview_page.dart'
    show parseSkinExportResult, decodeExportPng;
import 'package:mc_localizer_flutter/ui/uv_paint_ops.dart';

Uint8List _blank() => Uint8List(64 * 64 * 4);

void main() {
  group('笔刷形状 brushShapeOffsets', () {
    test('方形逐尺寸与旧足迹一致（1→1、2→4、3→9、4→16）', () {
      expect(brushShapeOffsets(1, BrushShape.square).length, 1);
      expect(brushShapeOffsets(2, BrushShape.square).length, 4);
      expect(brushShapeOffsets(3, BrushShape.square).length, 9);
      expect(brushShapeOffsets(4, BrushShape.square).length, 16);
      // 旧实现：dy/dx ∈ -half .. size-1-half
      final legacy3 = <(int, int)>[
        for (var dy = -1; dy <= 1; dy++)
          for (var dx = -1; dx <= 1; dx++) (dx, dy),
      ];
      expect(brushShapeOffsets(3, BrushShape.square), legacy3);
    });

    test('圆形：1→1、2→4、3 去四角 5 格、4 去四角 12 格', () {
      expect(brushShapeOffsets(1, BrushShape.circle), [(0, 0)]);
      expect(brushShapeOffsets(2, BrushShape.circle).length, 4);
      final c3 = brushShapeOffsets(3, BrushShape.circle);
      expect(c3.length, 5);
      expect(c3.contains((0, 0)), isTrue);
      expect(c3.any((o) => o.$1.abs() == 1 && o.$2.abs() == 1), isFalse);
      final c4 = brushShapeOffsets(4, BrushShape.circle);
      expect(c4.length, 12);
      // 4 号的四个角 (±2,±2 邻域) 不在足迹里
      expect(c4.any((o) => o.$1.abs() == 2 && o.$2.abs() == 2), isFalse);
    });

    test('十字：3 号 5 格（过中心横竖），4 号 12 格', () {
      final k3 = brushShapeOffsets(3, BrushShape.cross);
      expect(k3.length, 5);
      expect(k3.toSet(), {(0, 0), (-1, 0), (1, 0), (0, -1), (0, 1)});
      expect(brushShapeOffsets(4, BrushShape.cross).length, 12);
      expect(brushShapeOffsets(1, BrushShape.cross), [(0, 0)]);
    });
  });

  group('不透明度 source-over 混合', () {
    test('黑底叠 50% 白 → 中灰且不透明', () {
      const dst = Color(0xFF000000);
      const src = Color(0xFFFFFFFF);
      final out = blendOver(dst, src, 0.5);
      expect((out.a * 255).round(), 255);
      expect((out.r * 255).round(), inInclusiveRange(126, 129));
      expect((out.g * 255).round(), inInclusiveRange(126, 129));
    });

    test('透明底叠 50% 红 → 半透明红', () {
      final out = blendOver(null, const Color(0xFFFF0000), 0.5);
      expect((out.a * 255).round(), inInclusiveRange(126, 129));
      expect((out.r * 255).round(), 255);
      expect((out.b * 255).round(), 0);
    });

    test('acceptance：50% 笔触两次经过同一格不会变成完全不透明', () {
      final pixels = _blank();
      // 起笔前快照（全透明），白笔 50% 连续两次落在同一格
      final base = Uint8List.fromList(pixels);
      blendCell(pixels, 10, 10, const Color(0xFFFFFFFF), opacity: 0.5, base: base);
      final once = readCell(pixels, 10, 10)!;
      blendCell(pixels, 10, 10, const Color(0xFFFFFFFF), opacity: 0.5, base: base);
      final twice = readCell(pixels, 10, 10)!;
      expect((twice.a * 255).round(), (once.a * 255).round());
      expect((twice.a * 255).round(), inInclusiveRange(126, 129));
      expect((twice.a * 255).round() < 250, isTrue);
    });

    test('opacity=1 退化为直接覆盖（与旧行为一致）', () {
      final pixels = _blank();
      writeCell(pixels, 3, 3, const Color(0xFF112233));
      blendCell(pixels, 3, 3, const Color(0xFFAABBCC), opacity: 1.0);
      final c = readCell(pixels, 3, 3)!;
      expect(c.toARGB32(), const Color(0xFFAABBCC).toARGB32());
    });
  });

  group('抖动笔刷', () {
    test('棋盘格：density 50% 只落一半，按 (x+y) 奇偶交替', () {
      var pass = 0;
      for (var y = 0; y < 4; y++) {
        for (var x = 0; x < 4; x++) {
          final ok = ditherPasses(DitherMode.checker, x, y, 0.5);
          expect(ok, (x + y).isEven);
          if (ok) pass++;
        }
      }
      expect(pass, 8);
      expect(ditherPasses(DitherMode.checker, 0, 0, 0.2), isFalse);
      expect(ditherPasses(DitherMode.checker, 1, 0, 0.2), isFalse);
    });

    test('有序抖动：4×4 恰好 16 个阈值，density 50% 落 8 格、100% 全落、0 不落', () {
      final thresholds = <int>{};
      var pass50 = 0;
      for (var y = 0; y < 4; y++) {
        for (var x = 0; x < 4; x++) {
          thresholds.add(bayerThreshold(x, y));
          if (ditherPasses(DitherMode.bayer, x, y, 0.5)) pass50++;
          expect(ditherPasses(DitherMode.bayer, x, y, 1.0), isTrue);
          expect(ditherPasses(DitherMode.bayer, x, y, 0.0), isFalse);
        }
      }
      expect(thresholds.length, 16);
      expect(thresholds.reduce((a, b) => a > b ? a : b), 15);
      expect(pass50, 8);
    });

    test('关闭时恒落笔；确定性（重复调用结果一致）', () {
      expect(ditherPasses(DitherMode.none, 3, 7, 0.0), isTrue);
      final a = [
        for (var i = 0; i < 16; i++)
          ditherPasses(DitherMode.bayer, i % 4, i ~/ 4, 0.37),
      ];
      final b = [
        for (var i = 0; i < 16; i++)
          ditherPasses(DitherMode.bayer, i % 4, i ~/ 4, 0.37),
      ];
      expect(a, b);
    });
  });

  group('渐变填充', () {
    test('线性：左上=from、右下=to，区域外不动，返回格数正确', () {
      final pixels = _blank();
      const area = UvRect(4, 6, 5, 3);
      final n = fillGradient(
        pixels,
        from: const Color(0xFF000000),
        to: const Color(0xFFFFFFFF),
        area: area,
      );
      expect(n, 15);
      final tl = readCell(pixels, 4, 6)!;
      final br = readCell(pixels, 8, 8)!;
      expect(tl.toARGB32(), const Color(0xFF000000).toARGB32());
      expect(br.toARGB32(), const Color(0xFFFFFFFF).toARGB32());
      // 区域外保持透明
      expect(readCell(pixels, 3, 6)!.a, 0);
      expect(readCell(pixels, 9, 6)!.a, 0);
      // 中间格是中间灰（严格介于两者）
      final mid = readCell(pixels, 6, 7)!;
      expect(mid.r, greaterThan(0.0));
      expect(mid.r, lessThan(1.0));
    });

    test('径向：中心≈from、四角≈to', () {
      final pixels = _blank();
      const area = UvRect(10, 10, 5, 5);
      fillGradient(
        pixels,
        from: const Color(0xFFFF0000),
        to: const Color(0xFF0000FF),
        area: area,
        radial: true,
      );
      final c = readCell(pixels, 12, 12)!;
      expect(c.r, greaterThan(0.95));
      expect(c.b, lessThan(0.1));
      final corner = readCell(pixels, 10, 10)!;
      expect(corner.b, greaterThan(0.9));
      expect(corner.r, lessThan(0.1));
    });

    test('选区限制对渐变生效：只改 mask 内的格', () {
      final pixels = _blank();
      // 只选左半 3 列
      final mask = Uint8List(64 * 64);
      for (var y = 10; y < 15; y++) {
        for (var x = 10; x < 13; x++) {
          mask[y * 64 + x] = 1;
        }
      }
      final n = fillGradient(
        pixels,
        from: const Color(0xFF00FF00),
        to: const Color(0xFFFFFF00),
        area: const UvRect(10, 10, 5, 5),
        mask: mask,
      );
      expect(n, 15);
      expect(readCell(pixels, 10, 10)!.a, greaterThan(0.9));
      expect(readCell(pixels, 12, 12)!.a, greaterThan(0.9));
      // 右两列不在选区里 → 保持透明
      expect(readCell(pixels, 13, 12)!.a, 0);
      expect(readCell(pixels, 14, 14)!.a, 0);
    });

    test('限定主色板：结果只取色板里已有的颜色', () {
      final pixels = _blank();
      const pal = [Color(0xFF102030), Color(0xFFE0F0FF)];
      fillGradient(
        pixels,
        from: const Color(0xFF000000),
        to: const Color(0xFFFFFFFF),
        area: const UvRect(0, 0, 8, 8),
        palette: pal,
      );
      final seen = <int>{};
      for (var y = 0; y < 8; y++) {
        for (var x = 0; x < 8; x++) {
          seen.add(readCell(pixels, x, y)!.toARGB32());
        }
      }
      expect(seen.difference(pal.map((e) => e.toARGB32()).toSet()), isEmpty);
    });

    test('确定性：同输入两次填充逐字节一致', () {
      final a = _blank(), b = _blank();
      fillGradient(a,
          from: const Color(0xFF112233),
          to: const Color(0xFF998877),
          area: const UvRect(20, 20, 8, 12));
      fillGradient(b,
          from: const Color(0xFF112233),
          to: const Color(0xFF998877),
          area: const UvRect(20, 20, 8, 12));
      expect(a, b);
    });
  });

  group('导出结果解析（二期③ Dart 侧）', () {
    test('JSON 字符串与 Map 两种形态都能解析', () {
      const url = 'data:image/png;base64,iVBORw0KGgo=';
      final asJson = jsonEncode({
        'ok': true,
        'dataUrl': url,
        'width': 800,
        'height': 600,
        'pose': 'walk',
        'bg': 'transparent',
        'scale': 2,
      });
      final r1 = parseSkinExportResult(asJson)!;
      expect(r1.ok, isTrue);
      expect(r1.dataUrl, url);
      expect(r1.width, 800);
      expect(r1.height, 600);
      final r2 = parseSkinExportResult({
        'ok': true,
        'dataUrl': url,
        'width': 400,
        'height': 300,
      })!;
      expect(r2.ok, isTrue);
      expect(r2.width, 400);
    });

    test('页面报错 / 非 PNG / 乱码都给出失败结果而不是静默成功', () {
      final err = parseSkinExportResult({'ok': false, 'error': '未知姿势'})!;
      expect(err.ok, isFalse);
      expect(err.error, contains('未知姿势'));
      expect(parseSkinExportResult({'ok': true, 'dataUrl': 'http://x'})!.ok,
          isFalse);
      expect(parseSkinExportResult('not json at all'), isNull);
      expect(parseSkinExportResult(null), isNull);
    });

    test('base64 解码只接受 PNG data URL', () {
      final bytes = decodeExportPng('data:image/png;base64,AAAA');
      expect(bytes, [0, 0, 0]);
      expect(decodeExportPng('data:text/plain;base64,AAAA'), isNull);
      expect(decodeExportPng('data:image/png;base64,@@@'), isNull);
    });
  });
}