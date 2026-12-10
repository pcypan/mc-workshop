/// 64×64 皮肤 UV 画布上的像素级编辑算法。
///
/// 从 `manual_skin_painter_page.dart` 抽出来单独成文件，是为了让这些算法
/// **能被单元测试直接验证**——它们是纯函数，输入 `Uint8List` + 网格坐标 +
/// 颜色，原地改写像素。放在 State 类里做私有方法的话，只能靠 widget 测试
/// 去驱动真实手势，既慢又难断言。
///
/// 所有函数都假定画布是 64×64、RGBA8888、行优先（和皮肤贴图一致）。
/// 越界一律静默忽略——调用方（手势）本来就可能给出边缘坐标。
library;

import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart' show HSLColor;

/// 画布边长（皮肤贴图固定 64）。
const int kCanvasSize = 64;

/// 读一格的颜色；越界或无效返回 null。
ui.Color? readCell(Uint8List pixels, int x, int y) {
  if (x < 0 || y < 0 || x >= kCanvasSize || y >= kCanvasSize) return null;
  final i = (y * kCanvasSize + x) * 4;
  return ui.Color.fromARGB(
    pixels[i + 3],
    pixels[i],
    pixels[i + 1],
    pixels[i + 2],
  );
}

/// 写一格。[color] 为 null 表示擦成透明。
void writeCell(Uint8List pixels, int x, int y, ui.Color? color) {
  if (x < 0 || y < 0 || x >= kCanvasSize || y >= kCanvasSize) return;
  final i = (y * kCanvasSize + x) * 4;
  if (color == null) {
    pixels[i] = 0;
    pixels[i + 1] = 0;
    pixels[i + 2] = 0;
    pixels[i + 3] = 0;
    return;
  }
  pixels[i] = (color.r * 255).round();
  pixels[i + 1] = (color.g * 255).round();
  pixels[i + 2] = (color.b * 255).round();
  pixels[i + 3] = (color.a * 255).round();
}

/// 一块矩形区域（含边界）。
class UvRect {
  final int x;
  final int y;
  final int w;
  final int h;
  const UvRect(this.x, this.y, this.w, this.h);

  int get right => x + w - 1;
  int get bottom => y + h - 1;

  bool contains(int gx, int gy) =>
      gx >= x && gx <= right && gy >= y && gy <= bottom;
}

/// 镜像轴：把 [gx] 映射到 [bounds] 内的对称格；不在范围内返回 null。
///
/// 只在**当前视图**里对称，不是全图对称。聚焦「头·面」时镜像就只发生在
/// 脸上——否则画左眼会莫名其妙在右腿上出现一个点。
int? mirrorX(int gx, UvRect bounds) {
  final local = gx - bounds.x;
  if (local < 0 || local >= bounds.w) return null;
  return bounds.x + (bounds.w - 1 - local);
}

/// 油漆桶填充：从 (gx,gy) 起把连通同色区域整块换成 [color]。
///
/// 用显式栈而非递归：整块 64×64 要 4096 次调用，递归会把 Dart 栈打爆。
/// 同色判定按 RGBA 全等——半透明像素和全透明像素必须能区分开。
///
/// [bounds] 限定填充范围。**这一步不能省**：不限定的话，点在脸上会把整个
/// 身体一起改色，因为皮肤 UV 图里相邻部位往往是同一片底色。
void floodFill(
  Uint8List pixels,
  int gx,
  int gy,
  ui.Color color, {
  required UvRect bounds,
}) {
  if (!bounds.contains(gx, gy)) return;
  if (gx < 0 || gy < 0 || gx >= kCanvasSize || gy >= kCanvasSize) return;

  final si = (gy * kCanvasSize + gx) * 4;
  final target = (
    pixels[si],
    pixels[si + 1],
    pixels[si + 2],
    pixels[si + 3],
  );
  final repl = (
    (color.r * 255).round(),
    (color.g * 255).round(),
    (color.b * 255).round(),
    (color.a * 255).round(),
  );
  if (target == repl) return; // 已经是目标色，省掉整个遍历

  bool same(int x, int y) {
    final i = (y * kCanvasSize + x) * 4;
    return pixels[i] == target.$1 &&
        pixels[i + 1] == target.$2 &&
        pixels[i + 2] == target.$3 &&
        pixels[i + 3] == target.$4;
  }

  final stack = <(int, int)>[(gx, gy)];
  final seen = <int>{};
  while (stack.isNotEmpty) {
    final (x, y) = stack.removeLast();
    if (!bounds.contains(x, y)) continue;
    if (x < 0 || y < 0 || x >= kCanvasSize || y >= kCanvasSize) continue;
    final key = y * kCanvasSize + x;
    if (!seen.add(key)) continue;
    if (!same(x, y)) continue;
    writeCell(pixels, x, y, color);
    stack.add((x + 1, y));
    stack.add((x - 1, y));
    stack.add((x, y + 1));
    stack.add((x, y - 1));
  }
}

/// Bresenham 直线。返回经过的格数（便于测试断言）。
int drawLine(
  Uint8List pixels,
  int x0,
  int y0,
  int x1,
  int y1,
  ui.Color? color,
) {
  var x = x0, y = y0;
  final dx = (x1 - x0).abs();
  final dy = -(y1 - y0).abs();
  final sx = x0 < x1 ? 1 : -1;
  final sy = y0 < y1 ? 1 : -1;
  var err = dx + dy;
  var count = 0;
  while (true) {
    writeCell(pixels, x, y, color);
    count++;
    if (x == x1 && y == y1) break;
    final e2 = 2 * err;
    if (e2 >= dy) {
      err += dy;
      x += sx;
    }
    if (e2 <= dx) {
      err += dx;
      y += sy;
    }
    // 保险：理论上 Bresenham 一定终止，坐标异常时避免死循环。
    if (count > kCanvasSize * kCanvasSize) break;
  }
  return count;
}

/// 矩形：描外框或填满内部。
void drawRect(
  Uint8List pixels,
  int x0,
  int y0,
  int x1,
  int y1, {
  required bool fill,
  required ui.Color? color,
}) {
  final left = x0 < x1 ? x0 : x1;
  final right = x0 < x1 ? x1 : x0;
  final top = y0 < y1 ? y0 : y1;
  final bottom = y0 < y1 ? y1 : y0;

  if (fill) {
    for (var y = top; y <= bottom; y++) {
      for (var x = left; x <= right; x++) {
        writeCell(pixels, x, y, color);
      }
    }
    return;
  }
  for (var x = left; x <= right; x++) {
    writeCell(pixels, x, top, color);
    writeCell(pixels, x, bottom, color);
  }
  for (var y = top; y <= bottom; y++) {
    writeCell(pixels, left, y, color);
    writeCell(pixels, right, y, color);
  }
}

/// 明暗笔：把已有像素的明度微调一档，空白格跳过。
///
/// 用 HSL 明度而不是乘算 RGB 通道：后者提亮深棕色会把它洗成灰色（色相漂移），
/// 加深浅色会把色相一起压掉。明度单轴调整能保住原来的色相。
void shadeCell(
  Uint8List pixels,
  int x,
  int y, {
  required double delta,
}) {
  final cur = readCell(pixels, x, y);
  if (cur == null || cur.a == 0) return;
  final hsl = HSLColor.fromColor(cur);
  final out = hsl.withLightness((hsl.lightness + delta).clamp(0.0, 1.0));
  writeCell(pixels, x, y, out.toColor().withValues(alpha: cur.a));
}
