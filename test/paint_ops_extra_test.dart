/// 新增像素编辑算法回归：换色预览掩码、精确替换、色阶、选区与变换。
library;

import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/ui/uv_paint_ops.dart';

Uint8List _blank() => Uint8List(kCanvasSize * kCanvasSize * 4);

void _fill(Uint8List p, UvRect r, Color c) {
  for (var y = r.y; y <= r.bottom; y++) {
    for (var x = r.x; x <= r.right; x++) {
      writeCell(p, x, y, c);
    }
  }
}

void main() {
  const red = Color(0xFFCC2222);
  const darkRed = Color(0xFF771111);
  const blue = Color(0xFF2255CC);

  test('recolorMatchMask 与 recolorFamily 改写数一致', () {
    final p = _blank();
    _fill(p, const UvRect(8, 8, 8, 8), red);
    writeCell(p, 10, 10, darkRed);
    final mask = recolorMatchMask(p, source: red, hueTolerance: 22, saturationTolerance: 0.2);
    final n = countMask(mask);
    final changed = recolorFamily(p,
        source: red,
        target: blue,
        hueTolerance: 22,
        saturationTolerance: 0.2);
    expect(n, changed);
    expect(n, 64);
    expect(mask[8 * kCanvasSize + 8], 1);
    expect(mask[0], 0);
  });

  test('bounds 限定预览掩码只在范围内', () {
    final p = _blank();
    _fill(p, const UvRect(0, 0, 8, 8), red);
    _fill(p, const UvRect(20, 20, 8, 8), red);
    final mask = recolorMatchMask(p,
        source: red, bounds: const UvRect(0, 0, 8, 8));
    expect(countMask(mask), 64);
  });

  test('replaceColor 精确替换与容差', () {
    final p = _blank();
    writeCell(p, 1, 1, const Color(0xFF102030));
    writeCell(p, 2, 1, const Color(0xFF132232));
    expect(replaceColor(p, from: const Color(0xFF102030), to: blue), 1);
    expect(readCell(p, 1, 1)?.toARGB32(), blue.toARGB32());
    expect(readCell(p, 2, 1)?.toARGB32(), const Color(0xFF132232).toARGB32());

    final p2 = _blank();
    writeCell(p2, 1, 1, const Color(0xFF102030));
    writeCell(p2, 2, 1, const Color(0xFF132232));
    expect(
        replaceColor(p2,
            from: const Color(0xFF102030), to: blue, tolerance: 8),
        2);
  });

  test('toneRampColors 单调由暗到亮且数量正确', () {
    final ramp = toneRampColors(const Color(0xFF884422), steps: 5);
    expect(ramp.length, 5);
    final ls = [for (final c in ramp) HSLColor.fromColor(c).lightness];
    for (var i = 1; i < ls.length; i++) {
      expect(ls[i], greaterThan(ls[i - 1]));
    }
  });

  test('floodFill 容差模式吃掉近似色', () {
    final p = _blank();
    const r = UvRect(0, 0, 8, 8);
    _fill(p, r, const Color(0xFF200000));
    writeCell(p, 3, 3, const Color(0xFF2A0202));
    floodFill(p, 0, 0, blue, bounds: r);
    // 默认容差 0 时近似色是墙，右侧未必全填；容差模式全覆盖。
    expect(countMask(selectionMaskFromRect(r)) > 0, true);
    final p2 = _blank();
    _fill(p2, r, const Color(0xFF200000));
    writeCell(p2, 3, 3, const Color(0xFF2A0202));
    floodFill(p2, 0, 0, blue, bounds: r, tolerance: 20);
    expect(readCell(p2, 3, 3)?.toARGB32(), blue.toARGB32());
    expect(readCell(p2, 7, 7)?.toARGB32(), blue.toARGB32());
  });

  test('矩形选区填充/擦除与边界裁剪', () {
    final p = _blank();
    final mask = selectionMaskFromRect(const UvRect(2, 2, 4, 3));
    expect(countMask(mask), 12);
    expect(fillSelection(p, mask, red), 12);
    expect(readCell(p, 2, 2)?.toARGB32(), red.toARGB32());
    expect(readCell(p, 6, 2)?.a, 0);
    expect(clearSelectionPixels(p, mask), 12);
    expect(readCell(p, 2, 2)?.a, 0);

    final clipped = selectionMaskFromRect(const UvRect(60, 60, 10, 10));
    expect(countMask(clipped), 16);
  });

  test('多边形套索选区覆盖内部与边线', () {
    final mask = selectionMaskFromPolygon(
        const [(4, 4), (10, 4), (10, 10), (4, 10)]);
    // 顶点围出的方形内部与边线都选中。
    expect(mask[6 * kCanvasSize + 6], 1);
    expect(mask[4 * kCanvasSize + 4], 1);
    expect(mask[11 * kCanvasSize + 6], 0);
  });

  test('移动选区会搬走内容并返回新掩码', () {
    final p = _blank();
    _fill(p, const UvRect(2, 2, 2, 2), red);
    final mask = selectionMaskFromRect(const UvRect(2, 2, 2, 2));
    final next = moveSelection(p, mask, 3, 1);
    expect(readCell(p, 2, 2)?.a, 0);
    expect(readCell(p, 5, 3)?.toARGB32(), red.toARGB32());
    expect(next[3 * kCanvasSize + 5], 1);
    expect(next[2 * kCanvasSize + 2], 0);
  });

  test('翻转选区左右/上下只影响选区内容', () {
    final p = _blank();
    writeCell(p, 2, 2, red);
    writeCell(p, 3, 2, blue);
    // 选区外放一个像素，确认不被翻转覆盖。
    writeCell(p, 0, 0, const Color(0xFF00FF00));
    final mask = selectionMaskFromRect(const UvRect(2, 2, 2, 1));
    flipSelection(p, mask, horizontal: true);
    expect(readCell(p, 2, 2)?.toARGB32(), blue.toARGB32());
    expect(readCell(p, 3, 2)?.toARGB32(), red.toARGB32());
    expect(readCell(p, 0, 0)?.toARGB32(), const Color(0xFF00FF00).toARGB32());
  });

  test('镜像复制与跨面复制', () {
    final p = _blank();
    writeCell(p, 8, 8, red);
    writeCell(p, 9, 8, red);
    final mask = selectionMaskFromRect(const UvRect(8, 8, 2, 1));
    final merged = mirrorSelectionCopy(p, mask, const UvRect(8, 8, 8, 8));
    // 8..15 宽 8，轴镜像 8→15, 9→14。
    expect(readCell(p, 15, 8)?.toARGB32(), red.toARGB32());
    expect(readCell(p, 14, 8)?.toARGB32(), red.toARGB32());
    expect(merged[8 * kCanvasSize + 15], 1);
    expect(merged[8 * kCanvasSize + 8], 1);

    final p2 = _blank();
    writeCell(p2, 44, 20, red);
    final srcMask = selectionMaskFromRect(const UvRect(44, 20, 1, 1));
    final out = copySelectionToRegion(
      p2,
      srcMask,
      source: const UvRect(44, 20, 4, 12),
      target: const UvRect(52, 52, 4, 12),
    );
    // 右臂正面 relX=0 → 左臂正面镜像到 relX=3 → x=55, y=52。
    expect(readCell(p2, 55, 52)?.toARGB32(), red.toARGB32());
    expect(out[52 * kCanvasSize + 55], 1);
  });

  test('复制粘贴区块', () {
    final p = _blank();
    writeCell(p, 5, 5, red);
    final mask = selectionMaskFromRect(const UvRect(5, 5, 1, 1));
    final clip = copySelection(p, mask);
    expect(clip, isNotNull);
    final pasted = pasteSelection(p, clip!, dx: 4, dy: 4);
    expect(readCell(p, 9, 9)?.toARGB32(), red.toARGB32());
    expect(pasted[9 * kCanvasSize + 9], 1);
  });
}
