/// UV 画布编辑算法：填充边界、直线、矩形、镜像、明暗。
///
/// 这些都是纯函数，直接喂像素断言即可——不用驱动 widget 手势，
/// 既快又能精确指到「哪一格错了」。
library;

import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/ui/uv_paint_ops.dart';

Uint8List _blank() => Uint8List(kCanvasSize * kCanvasSize * 4);

/// 把一块矩形填成某色（构造测试夹具用）。
void _fillRect(Uint8List p, UvRect r, Color c) {
  for (var y = r.y; y <= r.bottom; y++) {
    for (var x = r.x; x <= r.right; x++) {
      writeCell(p, x, y, c);
    }
  }
}

/// 统计某区域里某色的格数。
int _countColor(Uint8List p, UvRect r, Color c) {
  var n = 0;
  for (var y = r.y; y <= r.bottom; y++) {
    for (var x = r.x; x <= r.right; x++) {
      final got = readCell(p, x, y);
      if (got != null && got.toARGB32() == c.toARGB32()) n++;
    }
  }
  return n;
}

void main() {
  const red = Color(0xFFFF0000);
  const blue = Color(0xFF0000FF);
  const green = Color(0xFF00FF00);

  group('writeCell / readCell', () {
    test('写入后能原样读回', () {
      final p = _blank();
      writeCell(p, 3, 5, red);
      expect(readCell(p, 3, 5)?.toARGB32(), red.toARGB32());
    });

    test('写 null 擦成全透明', () {
      final p = _blank();
      writeCell(p, 3, 5, red);
      writeCell(p, 3, 5, null);
      expect(readCell(p, 3, 5)?.a, 0);
    });

    test('越界静默忽略，不崩也不改别的格', () {
      final p = _blank();
      writeCell(p, -1, 0, red);
      writeCell(p, 0, -1, red);
      writeCell(p, kCanvasSize, 0, red);
      writeCell(p, 0, kCanvasSize, red);
      expect(readCell(p, 0, 0)?.a, 0);
      expect(readCell(p, -1, 0), isNull);
    });
  });

  group('floodFill', () {
    test('把连通同色区域整块换掉', () {
      final p = _blank();
      const r = UvRect(8, 8, 8, 8); // 模拟「头·面」
      _fillRect(p, r, red);

      floodFill(p, 10, 10, blue, bounds: r);

      expect(_countColor(p, r, blue), 64, reason: '8×8 应全部变蓝');
      expect(_countColor(p, r, red), 0);
    });

    test('不越过 bounds 边界（防止点脸把身体一起填了）', () {
      final p = _blank();
      const face = UvRect(8, 8, 8, 8);
      // 脸和身体贴在一起、同色 —— 这正是皮肤 UV 图的现实情况。
      _fillRect(p, const UvRect(8, 8, 8, 16), red);

      floodFill(p, 10, 10, blue, bounds: face);

      expect(_countColor(p, face, blue), 64);
      // 脸下方那片仍是红：范围外不该被波及。
      expect(_countColor(p, const UvRect(8, 16, 8, 8), red), 64,
          reason: '越界填充会让用户以为点了整张图');
    });

    test('遇到不同色就停（不穿透轮廓）', () {
      final p = _blank();
      const r = UvRect(0, 0, 8, 8);
      _fillRect(p, r, red);
      // 中间竖一道绿墙，把区域切成左右两半。
      for (var y = 0; y < 8; y++) {
        writeCell(p, 4, y, green);
      }

      floodFill(p, 0, 0, blue, bounds: r);

      expect(readCell(p, 0, 0)?.toARGB32(), blue.toARGB32());
      // 墙右侧不该被填 —— 但如果从左侧出发走不到右侧，说明墙生效了。
      expect(readCell(p, 7, 0)?.toARGB32(), red.toARGB32());
      expect(readCell(p, 4, 0)?.toARGB32(), green.toARGB32());
    });

    test('目标色与填充色相同时不做任何事', () {
      final p = _blank();
      const r = UvRect(0, 0, 4, 4);
      _fillRect(p, r, red);
      final before = Uint8List.fromList(p);

      floodFill(p, 1, 1, red, bounds: r);

      expect(p, before);
    });

    test('全透明区域也能被填充（空白画布起手）', () {
      final p = _blank();
      const r = UvRect(0, 0, 4, 4);

      floodFill(p, 0, 0, red, bounds: r);

      expect(_countColor(p, r, red), 16);
    });
  });

  group('drawLine', () {
    test('水平线覆盖每一格', () {
      final p = _blank();
      drawLine(p, 2, 5, 9, 5, red);
      for (var x = 2; x <= 9; x++) {
        expect(readCell(p, x, 5)?.toARGB32(), red.toARGB32(), reason: 'x=$x');
      }
    });

    test('45° 斜线不出现断裂或偏移', () {
      final p = _blank();
      drawLine(p, 0, 0, 7, 7, red);
      for (var i = 0; i <= 7; i++) {
        expect(readCell(p, i, i)?.toARGB32(), red.toARGB32());
      }
    });

    test('反向绘制与正向结果一致', () {
      final a = _blank();
      final b = _blank();
      drawLine(a, 1, 2, 10, 6, red);
      drawLine(b, 10, 6, 1, 2, red);
      expect(a, b);
    });

    test('单点（起终点相同）只画一格', () {
      final p = _blank();
      final n = drawLine(p, 4, 4, 4, 4, red);
      expect(n, 1);
      expect(readCell(p, 4, 4)?.toARGB32(), red.toARGB32());
    });
  });

  group('drawRect', () {
    test('描边只画四条边，中空', () {
      final p = _blank();
      drawRect(p, 2, 2, 7, 7, fill: false, color: red);
      // 四条边
      expect(readCell(p, 2, 2)?.toARGB32(), red.toARGB32());
      expect(readCell(p, 7, 2)?.toARGB32(), red.toARGB32());
      expect(readCell(p, 2, 7)?.toARGB32(), red.toARGB32());
      expect(readCell(p, 7, 7)?.toARGB32(), red.toARGB32());
      // 内部必须还是空的
      expect(readCell(p, 4, 4)?.a, 0, reason: '描边模式不该填内部');
    });

    test('填满模式内部也是目标色', () {
      final p = _blank();
      drawRect(p, 2, 2, 7, 7, fill: true, color: red);
      expect(readCell(p, 4, 4)?.toARGB32(), red.toARGB32());
      expect(_countColor(p, const UvRect(2, 2, 6, 6), red), 36);
    });

    test('起终点反向拖拽结果相同', () {
      final a = _blank();
      final b = _blank();
      drawRect(a, 2, 2, 7, 7, fill: true, color: red);
      drawRect(b, 7, 7, 2, 2, fill: true, color: red);
      expect(a, b);
    });
  });

  group('mirrorX', () {
    test('8 宽的视图里 0↔7、3↔4', () {
      const b = UvRect(8, 0, 8, 8);
      expect(mirrorX(8, b), 15);
      expect(mirrorX(15, b), 8);
      expect(mirrorX(11, b), 12);
    });

    test('视图外返回 null（不会画到别的部位）', () {
      const b = UvRect(8, 0, 8, 8);
      expect(mirrorX(7, b), isNull);
      expect(mirrorX(16, b), isNull);
    });

    test('全图视图里中轴对称', () {
      const full = UvRect(0, 0, kCanvasSize, kCanvasSize);
      expect(mirrorX(0, full), 63);
      expect(mirrorX(63, full), 0);
      expect(mirrorX(31, full), 32);
    });
  });

  group('shadeCell', () {
    test('加深会让已画的格变暗', () {
      final p = _blank();
      writeCell(p, 0, 0, red);
      final before = readCell(p, 0, 0)!;

      shadeCell(p, 0, 0, delta: -0.08);
      final after = readCell(p, 0, 0)!;

      expect(after.computeLuminance(), lessThan(before.computeLuminance()));
    });

    test('提亮会让已画的格变亮', () {
      final p = _blank();
      writeCell(p, 0, 0, red);
      final before = readCell(p, 0, 0)!;

      shadeCell(p, 0, 0, delta: 0.08);
      final after = readCell(p, 0, 0)!;

      expect(after.computeLuminance(), greaterThan(before.computeLuminance()));
    });

    test('空白格不会被凭空画上颜色', () {
      final p = _blank();
      shadeCell(p, 0, 0, delta: 0.08);
      expect(readCell(p, 0, 0)?.a, 0, reason: '明暗笔只调整已有像素');
    });

    test('不会把明度推出 0..1 范围', () {
      final p = _blank();
      writeCell(p, 0, 0, const Color(0xFFFFFFFF));
      for (var i = 0; i < 20; i++) {
        shadeCell(p, 0, 0, delta: 0.08);
      }
      final c = readCell(p, 0, 0)!;
      expect(c.r, inInclusiveRange(0.0, 1.0));
      expect(c.g, inInclusiveRange(0.0, 1.0));
      expect(c.b, inInclusiveRange(0.0, 1.0));
    });

    test('黑色加深仍是黑色，不会变负或回弹', () {
      final p = _blank();
      writeCell(p, 0, 0, const Color(0xFF000000));
      shadeCell(p, 0, 0, delta: -0.08);
      final c = readCell(p, 0, 0)!;
      expect(c.computeLuminance(), 0.0);
    });
  });
}
