/// UV 画布编辑算法：填充边界、直线、矩形、镜像、明暗。
///
/// 这些都是纯函数，直接喂像素断言即可——不用驱动 widget 手势，
/// 既快又能精确指到「哪一格错了」。
library;

import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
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

  group('recolorFamily 智能换色', () {
    // 用 HSL 造红/蓝：换色算法在 HSL 空间工作，断言用色相而非精确 RGB。
    const source = Color(0xFFCC2222); // 深红，饱和度高
    const target = Color(0xFF2266CC); // 蓝

    double hueOf(Color c) => HSLColor.fromColor(c).hue;
    double lightOf(Color c) => HSLColor.fromColor(c).lightness;

    test('同色系像素被换成目标色相', () {
      final p = _blank();
      writeCell(p, 3, 3, source);
      final n = recolorFamily(p, source: source, target: target);
      expect(n, 1);
      final got = readCell(p, 3, 3)!;
      expect(hueOf(got), closeTo(hueOf(target), 12),
          reason: '红衣服应换成蓝色相');
    });

    test('保留明暗层次：暗红比亮红换后仍更暗', () {
      final p = _blank();
      // 用 HSL 造同色相的深红/浅红，模拟衣服的阴影与高光。
      final dark = HSLColor.fromAHSL(1, 0, 0.8, 0.25).toColor();
      final light = HSLColor.fromAHSL(1, 0, 0.8, 0.65).toColor();
      writeCell(p, 1, 1, dark);
      writeCell(p, 2, 1, light);
      // 源色相是 0（红），两格都在色相容差内。
      recolorFamily(p, source: HSLColor.fromAHSL(1, 0, 0.8, 0.45).toColor(),
          target: target);
      final gotDark = readCell(p, 1, 1)!;
      final gotLight = readCell(p, 2, 1)!;
      expect(lightOf(gotDark), lessThan(lightOf(gotLight)),
          reason: '阴影换后仍应比高光暗，不能被压成同一块');
      expect(hueOf(gotDark), closeTo(hueOf(target), 15));
      expect(hueOf(gotLight), closeTo(hueOf(target), 15));
    });

    test('色相相差大的像素不误伤（绿不被红换掉）', () {
      final p = _blank();
      writeCell(p, 0, 0, source);
      writeCell(p, 1, 0, green);
      final n = recolorFamily(p, source: source, target: target);
      expect(n, 1, reason: '绿色不应被算进红色系');
      expect(readCell(p, 1, 0)?.toARGB32(), green.toARGB32());
    });

    test('中性色（黑轮廓/白高光）保留不被换', () {
      final p = _blank();
      writeCell(p, 0, 0, source);
      writeCell(p, 1, 0, const Color(0xFF000000));
      writeCell(p, 2, 0, const Color(0xFFFFFFFF));
      recolorFamily(p, source: source, target: target);
      expect(readCell(p, 1, 0)?.toARGB32(), const Color(0xFF000000).toARGB32(),
          reason: '黑轮廓线不应被换色');
      expect(readCell(p, 2, 0)?.toARGB32(), const Color(0xFFFFFFFF).toARGB32(),
          reason: '白高光不应被换色');
      expect(hueOf(readCell(p, 0, 0)!), closeTo(hueOf(target), 12));
    });

    test('透明格跳过，换色不填空隙', () {
      final p = _blank();
      writeCell(p, 0, 0, source); // (0,0) 有色
      // (1,0) 保持透明
      recolorFamily(p, source: source, target: target);
      expect(readCell(p, 1, 0)?.a, 0);
    });

    test('bounds 限定：只换指定部位内的像素', () {
      final p = _blank();
      const r = UvRect(8, 8, 8, 8); // 模拟「头·面」
      _fillRect(p, r, source);
      writeCell(p, 0, 0, source); // 区域外也放一格红
      final n = recolorFamily(p, source: source, target: target, bounds: r);
      expect(n, 64, reason: '只应换区域里 8×8=64 格');
      expect(readCell(p, 0, 0)?.toARGB32(), source.toARGB32(),
          reason: '区域外的红不该被换');
      expect(hueOf(readCell(p, 8, 8)!), closeTo(hueOf(target), 12));
    });

    test('容差放宽可覆盖更大色系，收紧则更精确', () {
      // 造一个色相离源色 30° 的橙红。两次试验各用独立画布——
      // 否则第一次已经把源格换成了蓝色，第二次就没源色可换了。
      final orange = HSLColor.fromAHSL(1, 30, 0.8, 0.45).toColor();
      final pNarrow = _blank();
      writeCell(pNarrow, 0, 0, orange);
      writeCell(pNarrow, 1, 0, source);
      final narrow = recolorFamily(pNarrow, source: source, target: target,
          hueTolerance: 18);
      expect(narrow, 1, reason: '18° 容差下 30° 的橙红不该被换');

      final pWide = _blank();
      writeCell(pWide, 0, 0, orange);
      writeCell(pWide, 1, 0, source);
      final wide = recolorFamily(pWide, source: source, target: target,
          hueTolerance: 40);
      expect(wide, 2, reason: '40° 容差下两格都该被换');
    });

    test('换成很亮的目标色不会被压成一片纯白（层次保留）', () {
      // 回归：旧实现 newL = dst.l + (px.l - src.l) 直接 clamp，
      // 红衣服(l≈0.27) 换亮橙(l=0.85) 时 91% 的像素撞到 1.0，明度标准差
      // 0.154→0.043，衣服塌成一块没有阴影的白板。现在整体偏移要收进
      // 「最亮的格也不越界」的范围，宁可少亮一点也不能抹平层次。
      final p = _blank();
      for (var y = 0; y < 8; y++) {
        for (var x = 0; x < 8; x++) {
          final l = 0.15 + (y * 8 + x) / 63.0 * 0.75;
          writeCell(p, x, y, HSLColor.fromAHSL(1, 0, 0.75, l).toColor());
        }
      }
      final before = <double>[
        for (var y = 0; y < 8; y++)
          for (var x = 0; x < 8; x++) lightOf(readCell(p, x, y)!)
      ];

      final n = recolorFamily(
        p,
        source: HSLColor.fromAHSL(1, 0, 0.75, 0.45).toColor(),
        target: HSLColor.fromAHSL(1, 25, 1.0, 0.85).toColor(),
      );
      expect(n, 64);

      final after = <double>[
        for (var y = 0; y < 8; y++)
          for (var x = 0; x < 8; x++) lightOf(readCell(p, x, y)!)
      ];
      for (final v in after) {
        expect(v, lessThan(0.99), reason: '不该有任何一格被压成纯白');
      }
      double stdOf(List<double> v) {
        final m = v.reduce((a, b) => a + b) / v.length;
        final s = v.map((e) => (e - m) * (e - m)).reduce((a, b) => a + b);
        return (s / v.length);
      }

      expect(stdOf(after), greaterThan(stdOf(before) * 0.7),
          reason: '明度方差至少保留七成，衣服不能塌成一块');
      expect(lightOf(readCell(p, 7, 7)!),
          greaterThan(lightOf(readCell(p, 0, 0)!)),
          reason: '单调性：原来的高光换后仍比阴影亮');
      for (final v in after) {
        expect(v, greaterThan(0.15), reason: '整体不该被压到接近黑');
      }
    });

    test('extractDominantColors 提取主色并按数量降序', () {
      final p = _blank();
      _fillRect(p, const UvRect(0, 0, 8, 8), source); // 64 格红
      _fillRect(p, const UvRect(20, 0, 2, 2), green); // 4 格绿
      final top = extractDominantColors(p);
      expect(top.length, 2);
      expect(top[0].count, greaterThan(top[1].count));
      expect(top[0].color.r, greaterThan(top[0].color.b), reason: '第一主色是红');
      expect(top[1].color.g, greaterThan(top[1].color.r), reason: '第二主色是绿');
    });
  });
}
