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

// ===== 智能换色（皮肤编辑的核心）=====
//
// 与「填充」的区别：填充换的是**连通的同色块**（RGBA 全等），换色换的是
// **全图同色系**（色相/饱和度接近，明度可差很多）。后者才能做到「把红衣服
// 整体换成蓝衣服，连阴影和高光一起换，还保留原来的明暗层次」。

/// 中性色判定：饱和度极低或明度走到两端。这类像素的色相没有意义
/// （纯黑/纯白/灰），不该被当成某个彩色系的成员参与匹配——否则轮廓线、
/// 高光会被一起换掉。
bool _isNeutral(HSLColor c) =>
    c.saturation < 0.12 || c.lightness < 0.06 || c.lightness > 0.94;

/// 环形色相距离（度），0 表示同色相，红 (0°) 与红 (359°) 也算接近。
double _hueGap(double a, double b) {
  final d = (a - b).abs() % 360.0;
  return d > 180 ? 360 - d : d;
}

/// 智能换色：把 [pixels] 里与 [source] 同色系的像素换成 [target] 色系，
/// 保留每格相对源色的明暗偏移（阴影换后仍是阴影，高光仍是高光）。
///
/// [hueTolerance] 色相容差（度，默认 20）；[saturationTolerance] 饱和容差
/// （默认 0.20）。两者都可调大以覆盖更广的色系，但调大更容易误伤相邻色
/// （肤色和棕衣服都是暖色）——需要时配合 [bounds] 限定到某个部位。
/// [bounds] 为空表示全图。
///
/// 返回实际改写的像素数（用于 UI 预览「这次会改 N 格」）。
int recolorFamily(
  Uint8List pixels, {
  required ui.Color source,
  required ui.Color target,
  double hueTolerance = 20,
  double saturationTolerance = 0.20,
  UvRect? bounds,
}) {
  final src = HSLColor.fromColor(source);
  final dst = HSLColor.fromColor(target);
  final srcNeutral = _isNeutral(src);
  var changed = 0;

  for (var y = 0; y < kCanvasSize; y++) {
    for (var x = 0; x < kCanvasSize; x++) {
      if (bounds != null && !bounds.contains(x, y)) continue;
      final i = (y * kCanvasSize + x) * 4;
      final a = pixels[i + 3];
      if (a == 0) continue; // 透明格跳过，换色不该把空隙填上

      final px = HSLColor.fromColor(
          ui.Color.fromARGB(a, pixels[i], pixels[i + 1], pixels[i + 2]));
      final pxNeutral = _isNeutral(px);

      final bool match;
      if (srcNeutral) {
        // 源是灰/黑/白：按明度接近匹配所有中性色，色相无意义。
        match = pxNeutral && (px.lightness - src.lightness).abs() <= 0.30;
      } else {
        // 源是彩色：只匹配有彩色且色相/饱和度都接近的格。
        // 中性色（轮廓/高光）不换，保住皮肤的黑白骨架。
        match = !pxNeutral &&
            _hueGap(px.hue, src.hue) <= hueTolerance &&
            (px.saturation - src.saturation).abs() <= saturationTolerance;
      }
      if (!match) continue;

      // 相对明度偏移保留层次：深红阴影 -> 深蓝阴影，浅红高光 -> 浅蓝高光。
      final deltaL = px.lightness - src.lightness;
      final newL = (dst.lightness + deltaL).clamp(0.0, 1.0).toDouble();
      // 色相/饱和度以目标为主，只保留一小部分原像素的微差，让换色后
      // 同色系内部仍有细微变化，而不是糊成一块死板的纯色。
      final newH = srcNeutral
          ? dst.hue
          : (dst.hue + (px.hue - src.hue) * 0.25) % 360;
      final newS = (dst.saturation +
              (srcNeutral ? 0.0 : (px.saturation - src.saturation) * 0.30))
          .clamp(0.0, 1.0)
          .toDouble();

      writeCell(pixels, x, y,
          HSLColor.fromAHSL(a / 255.0, newH, newS, newL).toColor());
      changed++;
    }
  }
  return changed;
}

/// 从皮肤像素里提取出现最多的颜色，供换色面板做「点一下选源色」。
/// 按 4bit/通道量化统计，避免抗锯齿噪声裂出几十个近似色。
/// 返回 (颜色, 像素数) 按像素数降序，最多 [limit] 个。
List<({ui.Color color, int count})> extractDominantColors(
  Uint8List pixels, {
  int limit = 12,
}) {
  final buckets = <int, ({int r, int g, int b, int count})>{};
  for (var i = 0; i < pixels.length; i += 4) {
    if (pixels[i + 3] < 128) continue;
    final r = pixels[i], g = pixels[i + 1], b = pixels[i + 2];
    final key = ((r >> 4) << 8) | ((g >> 4) << 4) | (b >> 4);
    final cur = buckets[key];
    if (cur == null) {
      buckets[key] = (r: r, g: g, b: b, count: 1);
    } else {
      buckets[key] = (r: cur.r, g: cur.g, b: cur.b, count: cur.count + 1);
    }
  }
  final list = buckets.values.toList()..sort((a, b) => b.count.compareTo(a.count));
  return [
    for (final e in list.take(limit))
      (color: ui.Color.fromARGB(255, e.r, e.g, e.b), count: e.count)
  ];
}
