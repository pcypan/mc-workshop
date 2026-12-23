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

import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart' show HSLColor;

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
  int tolerance = 0,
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
    if (tolerance <= 0) {
      return pixels[i] == target.$1 &&
          pixels[i + 1] == target.$2 &&
          pixels[i + 2] == target.$3 &&
          pixels[i + 3] == target.$4;
    }
    // 容差模式：只比较颜色通道差，且要求透明/不透明状态一致。
    if ((pixels[i + 3] == 0) != (target.$4 == 0)) return false;
    return (pixels[i] - target.$1).abs() <= tolerance &&
        (pixels[i + 1] - target.$2).abs() <= tolerance &&
        (pixels[i + 2] - target.$3).abs() <= tolerance;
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

/// 软拐点压缩明度：超出 [0.18, 0.82] 的部分以指数方式渐近地挤进 0 / 1，
/// 而不是直接 `clamp`。
///
/// 直接 clamp 的后果是"换到很亮的目标色时整片像素撞到 1.0"——红衣服(l≈0.27)
/// 换成亮橙(l=0.85) 实测 91% 的像素被压成纯白，明度标准差 0.154→0.043，
/// 阴影和高光全部塌成一块没有层次的死白。软拐点保住了单调性（更亮的还是更亮），
/// 把层次压扁但不抹平，色相也留在可见范围内。
double _softLightness(double v) {
  const kneeHigh = 0.82;
  const kneeLow = 0.18;
  if (v > kneeHigh) {
    final t = (v - kneeHigh) / (1.0 - kneeHigh);
    return kneeHigh + (1.0 - kneeHigh) * (1.0 - math.exp(-t));
  }
  if (v < kneeLow) {
    final t = (kneeLow - v) / kneeLow;
    return kneeLow - kneeLow * (1.0 - math.exp(-t));
  }
  return v;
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

  bool matches(HSLColor px, bool pxNeutral) {
    if (srcNeutral) {
      // 源是灰/黑/白：按明度接近匹配所有中性色，色相无意义。
      return pxNeutral && (px.lightness - src.lightness).abs() <= 0.30;
    }
    // 源是彩色：只匹配有彩色且色相/饱和度都接近的格。
    // 中性色（轮廓/高光）不换，保住皮肤的黑白骨架。
    return !pxNeutral &&
        _hueGap(px.hue, src.hue) <= hueTolerance &&
        (px.saturation - src.saturation).abs() <= saturationTolerance;
  }

  // —— 第一遍：量出这批像素的明度跨度 ——
  //
  // 目标是「换色不换明暗骨架」：源色系的阴影/高光相对 src 的偏移要整段搬过去。
  // 但目标色两侧的空间可能装不下这一段——红衣服(l≈0.27) 换成亮橙(l=0.85) 时，
  // 直接把偏移加过去，最亮的那些格全部撞到 1.0，实测 91% 的像素变成纯白，
  // 明度标准差 0.154→0.043，衣服塌成一块没有阴影的白板。
  // 这里先量出 [minDelta, maxDelta]，再把整体偏移压到「最亮的格也不越界」为止：
  // 装不下就少抬一点（结果比选的颜色略暗，但层次完整），而不是压成白色。
  var minDelta = double.infinity;
  var maxDelta = -double.infinity;
  var matched = 0;
  for (var y = 0; y < kCanvasSize; y++) {
    for (var x = 0; x < kCanvasSize; x++) {
      if (bounds != null && !bounds.contains(x, y)) continue;
      final i = (y * kCanvasSize + x) * 4;
      final a = pixels[i + 3];
      if (a == 0) continue;
      final px = HSLColor.fromColor(
          ui.Color.fromARGB(a, pixels[i], pixels[i + 1], pixels[i + 2]));
      if (!matches(px, _isNeutral(px))) continue;
      final d = px.lightness - src.lightness;
      if (d < minDelta) minDelta = d;
      if (d > maxDelta) maxDelta = d;
      matched++;
    }
  }
  if (matched == 0) return 0;

  // 允许的整体偏移：先按「目标色 - 源色」的理想值，再收进不越界的范围。
  const ceiling = 0.98;
  const floor = 0.02;
  var offset = dst.lightness - src.lightness;
  if (src.lightness + maxDelta + offset > ceiling) {
    offset = ceiling - src.lightness - maxDelta;
  }
  if (src.lightness + minDelta + offset < floor) {
    offset = floor - src.lightness - minDelta;
  }

  // —— 第二遍：按定好的偏移整体搬移明度，色相/饱和度换成目标色系 ——
  var changed = 0;
  for (var y = 0; y < kCanvasSize; y++) {
    for (var x = 0; x < kCanvasSize; x++) {
      if (bounds != null && !bounds.contains(x, y)) continue;
      final i = (y * kCanvasSize + x) * 4;
      final a = pixels[i + 3];
      if (a == 0) continue;

      final px = HSLColor.fromColor(
          ui.Color.fromARGB(a, pixels[i], pixels[i + 1], pixels[i + 2]));
      if (!matches(px, _isNeutral(px))) continue;

      // 跨度已整体搬移，理论上不越界；软拐点只作为极端情况的兜底。
      final newL = _softLightness(px.lightness + offset);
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

// ===== 换色预览 / 精确替换 / 色阶 / 选区工具 =====

/// 换色命中判定（供 [recolorFamily] 与预览掩码共用，避免两处规则分叉）。
class _RecolorMatcher {
  _RecolorMatcher(ui.Color source, double hueTolerance, double saturationTolerance)
      : src = HSLColor.fromColor(source),
        hueTol = hueTolerance,
        satTol = saturationTolerance,
        srcNeutral = _isNeutral(HSLColor.fromColor(source));

  final HSLColor src;
  final double hueTol;
  final double satTol;
  final bool srcNeutral;

  bool matches(HSLColor px) {
    if (srcNeutral) {
      return _isNeutral(px) && (px.lightness - src.lightness).abs() <= 0.30;
    }
    return !_isNeutral(px) &&
        _hueGap(px.hue, src.hue) <= hueTol &&
        (px.saturation - src.saturation).abs() <= satTol;
  }
}

/// 计算 [recolorFamily] 会命中的像素掩码（1=命中），不修改像素。
///
/// 供换色面板实时预览「将替换 N 格」并高亮覆盖位置。
Uint8List recolorMatchMask(
  Uint8List pixels, {
  required ui.Color source,
  double hueTolerance = 20,
  double saturationTolerance = 0.20,
  UvRect? bounds,
}) {
  final mask = Uint8List(kCanvasSize * kCanvasSize);
  final m = _RecolorMatcher(source, hueTolerance, saturationTolerance);
  for (var y = 0; y < kCanvasSize; y++) {
    for (var x = 0; x < kCanvasSize; x++) {
      if (bounds != null && !bounds.contains(x, y)) continue;
      final i = (y * kCanvasSize + x) * 4;
      final a = pixels[i + 3];
      if (a == 0) continue;
      final px = HSLColor.fromColor(
          ui.Color.fromARGB(a, pixels[i], pixels[i + 1], pixels[i + 2]));
      if (m.matches(px)) mask[y * kCanvasSize + x] = 1;
    }
  }
  return mask;
}

/// 全局精确替换：把与 [from] 每通道差都不超过 [tolerance] 的不透明像素
/// 直接改成 [to]（不走色系、不保留明暗）。返回改写格数。
int replaceColor(
  Uint8List pixels, {
  required ui.Color from,
  required ui.Color to,
  int tolerance = 0,
  UvRect? bounds,
}) {
  final fr = (from.r * 255).round();
  final fg = (from.g * 255).round();
  final fb = (from.b * 255).round();
  final tr = (to.r * 255).round();
  final tg = (to.g * 255).round();
  final tb = (to.b * 255).round();
  var changed = 0;
  for (var y = 0; y < kCanvasSize; y++) {
    for (var x = 0; x < kCanvasSize; x++) {
      if (bounds != null && !bounds.contains(x, y)) continue;
      final i = (y * kCanvasSize + x) * 4;
      if (pixels[i + 3] == 0) continue;
      if ((pixels[i] - fr).abs() <= tolerance &&
          (pixels[i + 1] - fg).abs() <= tolerance &&
          (pixels[i + 2] - fb).abs() <= tolerance) {
        pixels[i] = tr;
        pixels[i + 1] = tg;
        pixels[i + 2] = tb;
        changed++;
      }
    }
  }
  return changed;
}

/// 从主色自动生成 [steps] 档色阶（暗→亮），供像素画明暗分层一键取色。
List<ui.Color> toneRampColors(ui.Color base, {int steps = 5}) {
  final n = steps < 2 ? 2 : (steps > 9 ? 9 : steps);
  final hsl = HSLColor.fromColor(base);
  final out = <ui.Color>[];
  for (var i = 0; i < n; i++) {
    final t = i / (n - 1); // 0 = 最暗，1 = 最亮
    final offset = (t - 0.5) * 0.36;
    final l = (hsl.lightness + offset).clamp(0.05, 0.95).toDouble();
    final s = (hsl.saturation * (1.0 - (t - 0.5) * 0.18)).clamp(0.0, 1.0).toDouble();
    out.add(HSLColor.fromAHSL(1, hsl.hue, s, l).toColor());
  }
  return out;
}

// ===== 选区 =====

/// 选中掩码格数。
int countMask(Uint8List mask) {
  var n = 0;
  for (final v in mask) {
    if (v != 0) n++;
  }
  return n;
}

Uint8List _emptyMask() => Uint8List(kCanvasSize * kCanvasSize);

/// 矩形选区掩码（自动裁到画布内）。
Uint8List selectionMaskFromRect(UvRect r) {
  final mask = _emptyMask();
  final left = r.x.clamp(0, kCanvasSize - 1);
  final top = r.y.clamp(0, kCanvasSize - 1);
  final right = r.right.clamp(0, kCanvasSize - 1);
  final bottom = r.bottom.clamp(0, kCanvasSize - 1);
  for (var y = top; y <= bottom; y++) {
    for (var x = left; x <= right; x++) {
      mask[y * kCanvasSize + x] = 1;
    }
  }
  return mask;
}

/// 套索多边形选区：顶点为格坐标，按中心点奇偶规则填充并补上边线格。
Uint8List selectionMaskFromPolygon(List<(int, int)> vertices) {
  final mask = _emptyMask();
  if (vertices.length < 3) return mask;
  // 边线：相邻顶点之间用 Bresenham 补格，避免细长选区漏线。
  for (var i = 0; i < vertices.length; i++) {
    final a = vertices[i];
    final b = vertices[(i + 1) % vertices.length];
    var x = a.$1, y = a.$2;
    final dx = (b.$1 - x).abs();
    final dy = -(b.$2 - y).abs();
    final sx = x < b.$1 ? 1 : -1;
    final sy = y < b.$2 ? 1 : -1;
    var err = dx + dy;
    var guard = 0;
    while (guard++ < 4096) {
      if (x >= 0 && y >= 0 && x < kCanvasSize && y < kCanvasSize) {
        mask[y * kCanvasSize + x] = 1;
      }
      if (x == b.$1 && y == b.$2) break;
      final e2 = 2 * err;
      if (e2 >= dy) {
        err += dy;
        x += sx;
      }
      if (e2 <= dx) {
        err += dx;
        y += sy;
      }
    }
  }
  // 内部：按行扫描线与多边形求交。
  final n = vertices.length;
  for (var y = 0; y < kCanvasSize; y++) {
    final cy = y + 0.5;
    final xs = <double>[];
    for (var i = 0; i < n; i++) {
      final x1 = vertices[i].$1 + 0.5;
      final y1 = vertices[i].$2 + 0.5;
      final x2 = vertices[(i + 1) % n].$1 + 0.5;
      final y2 = vertices[(i + 1) % n].$2 + 0.5;
      if ((y1 <= cy && y2 > cy) || (y2 <= cy && y1 > cy)) {
        final t = (cy - y1) / (y2 - y1);
        xs.add(x1 + t * (x2 - x1));
      }
    }
    xs.sort();
    for (var k = 0; k + 1 < xs.length; k += 2) {
      final xa = xs[k].floor();
      final xb = xs[k + 1].ceil() - 1;
      for (var x = xa; x <= xb; x++) {
        if (x >= 0 && x < kCanvasSize) mask[y * kCanvasSize + x] = 1;
      }
    }
  }
  return mask;
}

/// 选区包围盒；空选区返回 null。
UvRect? selectionBounds(Uint8List mask) {
  var minX = kCanvasSize, minY = kCanvasSize, maxX = -1, maxY = -1;
  for (var y = 0; y < kCanvasSize; y++) {
    for (var x = 0; x < kCanvasSize; x++) {
      if (mask[y * kCanvasSize + x] == 0) continue;
      if (x < minX) minX = x;
      if (x > maxX) maxX = x;
      if (y < minY) minY = y;
      if (y > maxY) maxY = y;
    }
  }
  if (maxX < 0) return null;
  return UvRect(minX, minY, maxX - minX + 1, maxY - minY + 1);
}

/// 用 [color] 填充选区（[color] 为 null 时擦除）。返回写入格数。
int fillSelection(Uint8List pixels, Uint8List mask, ui.Color? color) {
  var n = 0;
  for (var y = 0; y < kCanvasSize; y++) {
    for (var x = 0; x < kCanvasSize; x++) {
      if (mask[y * kCanvasSize + x] == 0) continue;
      writeCell(pixels, x, y, color);
      n++;
    }
  }
  return n;
}

/// 翻转选区（左右或上下），只动包围盒内的选中像素，未选中像素保持原位。
void flipSelection(Uint8List pixels, Uint8List mask,
    {bool horizontal = true}) {
  final b = selectionBounds(mask);
  if (b == null) return;
  final screen = <int, ui.Color?>{};
  for (var y = b.y; y <= b.bottom; y++) {
    for (var x = b.x; x <= b.right; x++) {
      if (mask[y * kCanvasSize + x] == 0) continue;
      final c = readCell(pixels, x, y);
      screen[y * kCanvasSize + x] = (c == null || c.a == 0) ? null : c;
    }
  }
  // 先擦掉选中位置，再按镜像写入，未选中位置不动。
  for (final key in screen.keys) {
    final x = key % kCanvasSize, y = key ~/ kCanvasSize;
    writeCell(pixels, x, y, null);
  }
  screen.forEach((key, c) {
    final x = key % kCanvasSize, y = key ~/ kCanvasSize;
    final tx = horizontal ? b.x + (b.right - x) : x;
    final ty = horizontal ? y : b.y + (b.bottom - y);
    writeCell(pixels, tx, ty, c);
  });
}

/// 移动选区内容 [dx],[dy] 格，返回移动后的新掩码（越界部分丢弃）。
Uint8List moveSelection(Uint8List pixels, Uint8List mask, int dx, int dy) {
  if (dx == 0 && dy == 0) return mask;
  final moved = <(int, int, int, ui.Color?)>[];
  for (var y = 0; y < kCanvasSize; y++) {
    for (var x = 0; x < kCanvasSize; x++) {
      if (mask[y * kCanvasSize + x] == 0) continue;
      final c = readCell(pixels, x, y);
      moved.add((x, y, 0, (c == null || c.a == 0) ? null : c));
    }
  }
  // 清空原选区位置。
  for (var y = 0; y < kCanvasSize; y++) {
    for (var x = 0; x < kCanvasSize; x++) {
      if (mask[y * kCanvasSize + x] != 0) writeCell(pixels, x, y, null);
    }
  }
  final next = _emptyMask();
  for (final (x, y, _, c) in moved) {
    final nx = x + dx, ny = y + dy;
    if (nx < 0 || ny < 0 || nx >= kCanvasSize || ny >= kCanvasSize) continue;
    writeCell(pixels, nx, ny, c);
    next[ny * kCanvasSize + nx] = 1;
  }
  return next;
}

/// 选区内容按当前视图/包围盒水平镜像后复制一份（原选区保留）。返回合并后的掩码。
Uint8List mirrorSelectionCopy(
  Uint8List pixels,
  Uint8List mask,
  UvRect bounds,
) {
  final cells = <(int, int, ui.Color?)>[];
  for (var y = 0; y < kCanvasSize; y++) {
    for (var x = 0; x < kCanvasSize; x++) {
      if (mask[y * kCanvasSize + x] == 0) continue;
      if (!bounds.contains(x, y)) continue;
      final c = readCell(pixels, x, y);
      cells.add((x, y, (c == null || c.a == 0) ? null : c));
    }
  }
  final out = Uint8List.fromList(mask);
  for (final (x, y, c) in cells) {
    if (c == null) continue;
    final mx = mirrorX(x, bounds);
    if (mx == null) continue;
    writeCell(pixels, mx, y, c);
    out[y * kCanvasSize + mx] = 1;
  }
  return out;
}

/// 把选区从 [source] 面复制到 [target] 面（例如右臂正面 → 左臂正面）。
/// 目标面尺寸与源面相同时按相对坐标映射，默认水平镜像。返回目标格掩码。
Uint8List copySelectionToRegion(
  Uint8List pixels,
  Uint8List mask, {
  required UvRect source,
  required UvRect target,
  bool mirror = true,
}) {
  final out = _emptyMask();
  if (source.w != target.w || source.h != target.h) return out;
  for (var y = 0; y < kCanvasSize; y++) {
    for (var x = 0; x < kCanvasSize; x++) {
      if (mask[y * kCanvasSize + x] == 0) continue;
      if (!source.contains(x, y)) continue;
      final c = readCell(pixels, x, y);
      if (c == null || c.a == 0) continue;
      final relX = x - source.x;
      final relY = y - source.y;
      final tx = target.x + (mirror ? target.w - 1 - relX : relX);
      final ty = target.y + relY;
      if (tx < 0 || ty < 0 || tx >= kCanvasSize || ty >= kCanvasSize) continue;
      writeCell(pixels, tx, ty, c);
      out[ty * kCanvasSize + tx] = 1;
    }
  }
  return out;
}

/// 清空选区像素（擦成透明）。返回擦除格数。
int clearSelectionPixels(Uint8List pixels, Uint8List mask) {
  var n = 0;
  for (var y = 0; y < kCanvasSize; y++) {
    for (var x = 0; x < kCanvasSize; x++) {
      if (mask[y * kCanvasSize + x] == 0) continue;
      writeCell(pixels, x, y, null);
      n++;
    }
  }
  return n;
}

/// 系统剪贴板（皮肤内部）：保存复制时的像素快照与选区掩码。
class SelectionClipboard {
  final Uint8List pixels;
  final Uint8List mask;
  final UvRect bounds;
  const SelectionClipboard({
    required this.pixels,
    required this.mask,
    required this.bounds,
  });
}

SelectionClipboard? copySelection(Uint8List pixels, Uint8List mask) {
  final b = selectionBounds(mask);
  if (b == null) return null;
  return SelectionClipboard(
    pixels: Uint8List.fromList(pixels),
    mask: Uint8List.fromList(mask),
    bounds: b,
  );
}

/// 把剪贴板粘到 (b.x+dx, b.y+dy)，返回粘贴区域掩码。
Uint8List pasteSelection(
  Uint8List pixels,
  SelectionClipboard clip, {
  int dx = 0,
  int dy = 0,
}) {
  final out = _emptyMask();
  for (var y = clip.bounds.y; y <= clip.bounds.bottom; y++) {
    for (var x = clip.bounds.x; x <= clip.bounds.right; x++) {
      if (clip.mask[y * kCanvasSize + x] == 0) continue;
      final c = readCell(clip.pixels, x, y);
      if (c == null || c.a == 0) continue;
      final tx = x + dx, ty = y + dy;
      if (tx < 0 || ty < 0 || tx >= kCanvasSize || ty >= kCanvasSize) continue;
      writeCell(pixels, tx, ty, c);
      out[ty * kCanvasSize + tx] = 1;
    }
  }
  return out;
}

// ===== 笔刷增强（四期）：不透明度 / 形状 / 抖动 / 渐变 =====
//
// 四条全部是纯函数、确定性（不引随机数），输入当前层像素 + 可选选区掩码，
// 便于单测钉住「连续笔触对同一格只混合一次」「选区限制同样作用于渐变/抖动」。

/// 笔刷形状。
enum BrushShape {
  square('方形'),
  circle('圆形'),
  cross('十字');

  const BrushShape(this.label);
  final String label;
}

/// 抖动模式。
enum DitherMode {
  none('关'),
  checker('棋盘格'),
  bayer('有序抖动');

  const DitherMode(this.label);
  final String label;
}

/// 笔刷形状在锚点周围覆盖的格子偏移（确定性）。
///
/// 尺寸 1..4 与既有 `_brushSize` 语义一致：锚点落在足迹中央（偶数尺寸时
/// 足迹范围是 `-half .. size-1-half`，与方形笔刷的旧行为逐格相同）。
/// - 方形：整个 `size×size`；
/// - 圆形：按到足迹中心的距离取圆，3 号去掉四角、4 号去掉四角成 12 格；
/// - 十字：过中心的横竖两条（3 号 5 格、4 号 12 格）。
List<(int, int)> brushShapeOffsets(int size, BrushShape shape) {
  final s = size.clamp(1, 4);
  final half = s ~/ 2;
  final center = s.isOdd ? 0.5 : 0.0;
  final radius = s / 2 - 0.25;
  final out = <(int, int)>[];
  for (var dy = -half; dy <= s - 1 - half; dy++) {
    for (var dx = -half; dx <= s - 1 - half; dx++) {
      final rx = dx + 0.5 - center;
      final ry = dy + 0.5 - center;
      final ok = switch (shape) {
        BrushShape.square => true,
        BrushShape.circle => rx * rx + ry * ry <= radius * radius + 1e-9,
        BrushShape.cross => rx.abs() <= 0.5 || ry.abs() <= 0.5,
      };
      if (ok) out.add((dx, dy));
    }
  }
  return out;
}

/// source-over 混合：把 [src] 以 [opacity]（0..1）叠到 [dst] 上。
///
/// 按 straight alpha 计算：`outA = sa + da*(1-sa)`，
/// `outC = (cs*sa + cd*da*(1-sa)) / outA`。dst 为空表示底下完全透明。
/// 只叠一次：连续笔触要先把格子还原成「起笔前快照」再调它，避免越描越实。
ui.Color blendOver(ui.Color? dst, ui.Color src, double opacity) {
  final sa = (src.a * opacity.clamp(0.0, 1.0)).clamp(0.0, 1.0);
  if (dst == null || dst.a <= 0) {
    return ui.Color.fromARGB(
      (sa * 255).round().clamp(0, 255),
      (src.r * 255).round().clamp(0, 255),
      (src.g * 255).round().clamp(0, 255),
      (src.b * 255).round().clamp(0, 255),
    );
  }
  final da = dst.a.clamp(0.0, 1.0);
  final outA = sa + da * (1 - sa);
  if (outA <= 0) return const ui.Color(0x00000000);
  double chan(double cs, double cd) =>
      ((cs * sa + cd * da * (1 - sa)) / outA).clamp(0.0, 1.0);
  return ui.Color.fromARGB(
    (outA * 255).round().clamp(0, 255),
    (chan(src.r, dst.r) * 255).round().clamp(0, 255),
    (chan(src.g, dst.g) * 255).round().clamp(0, 255),
    (chan(src.b, dst.b) * 255).round().clamp(0, 255),
  );
}

/// 在半透明笔刷下写一格：[base] 非空时以 base 里那一格作为「起笔前底色」，
/// 保证同一笔里重复经过同一格只混合一次；[base] 为空则直接叠在当前像素上。
/// opacity >= 1 时退化为直接覆盖（与旧行为逐位一致）。
void blendCell(
  Uint8List pixels,
  int x,
  int y,
  ui.Color src, {
  double opacity = 1.0,
  Uint8List? base,
}) {
  if (x < 0 || y < 0 || x >= kCanvasSize || y >= kCanvasSize) return;
  if (opacity >= 0.999) {
    writeCell(pixels, x, y, src);
    return;
  }
  final under = readCell(base ?? pixels, x, y);
  writeCell(pixels, x, y, blendOver(under, src, opacity));
}

/// 4×4 Bayer 有序抖动矩阵（阈值 0..15）。
const List<List<int>> kBayer4 = [
  [0, 8, 2, 10],
  [12, 4, 14, 6],
  [3, 11, 1, 9],
  [15, 7, 13, 5],
];

int bayerThreshold(int x, int y) => kBayer4[y & 3][x & 3];

/// 这一格在给定抖动模式下是否落笔。
///
/// [density] 为 0..1 的落笔密度（与笔刷不透明度共用同一个滑块）：
/// - 棋盘格：偶数格阈值 0.25、奇数格阈值 0.75 —— density ≤ 0.25 不落笔，
///   0.25 < density ≤ 0.75 落一半（棋盘格），> 0.75 落满；
/// - 有序抖动：阈值 `(bayer+0.5)/16`，density 50% 恰好落一半，100% 全落；
/// - 关闭：恒落笔。
bool ditherPasses(DitherMode mode, int x, int y, double density) {
  final d = density.clamp(0.0, 1.0);
  return switch (mode) {
    DitherMode.none => true,
    DitherMode.checker => d > (((x + y) & 1) == 0 ? 0.25 : 0.75),
    DitherMode.bayer => d > (bayerThreshold(x, y) + 0.5) / 16.0,
  };
}

/// 两色线性插值（含 alpha）。
ui.Color lerpColor(ui.Color a, ui.Color b, double t) {
  final k = t.clamp(0.0, 1.0);
  double mix(double x, double y) => x + (y - x) * k;
  return ui.Color.fromARGB(
    (mix(a.a, b.a) * 255).round().clamp(0, 255),
    (mix(a.r, b.r) * 255).round().clamp(0, 255),
    (mix(a.g, b.g) * 255).round().clamp(0, 255),
    (mix(a.b, b.b) * 255).round().clamp(0, 255),
  );
}

/// 把颜色吸附到色板里最近的一格（RGB 欧氏距离；并列时取色板里靠前的）。
ui.Color snapToPalette(ui.Color c, List<ui.Color> palette) {
  if (palette.isEmpty) return c;
  var best = palette.first;
  var bestD = double.infinity;
  for (final p in palette) {
    final dr = p.r - c.r, dg = p.g - c.g, db = p.b - c.b, da = p.a - c.a;
    final d = dr * dr + dg * dg + db * db + da * da;
    if (d < bestD) {
      bestD = d;
      best = p;
    }
  }
  return best;
}

/// 渐变填充：从 [from] 到 [to] 在 [area] 内插值落笔。
///
/// [radial] 为 false 时沿左上 → 右下的对角线做线性渐变；为 true 时从
/// [area] 中心向四周径向渐变。[mask] 非空时只写 mask!=0 的格（选区限制）。
/// [palette] 非空时每个结果色吸附到色板最近色 —— 满足「限定在皮肤主色板内
/// 插值」，出来的是一组已有肤色/衣服色的色带而不是一堆新颜色。
/// 返回落笔格数。
int fillGradient(
  Uint8List pixels, {
  required ui.Color from,
  required ui.Color to,
  required UvRect area,
  bool radial = false,
  Uint8List? mask,
  List<ui.Color>? palette,
}) {
  if (area.w <= 0 || area.h <= 0) return 0;
  final cx = area.x + (area.w - 1) / 2.0;
  final cy = area.y + (area.h - 1) / 2.0;
  var maxR = 1.0;
  if (radial) {
    for (final (px, py) in [
      (area.x, area.y),
      (area.right, area.y),
      (area.x, area.bottom),
      (area.right, area.bottom),
    ]) {
      final d = math.sqrt(
          (px - cx) * (px - cx) + (py - cy) * (py - cy));
      if (d > maxR) maxR = d;
    }
  }
  final pal = palette != null && palette.isNotEmpty ? palette : null;
  var n = 0;
  for (var y = area.y; y <= area.bottom; y++) {
    for (var x = area.x; x <= area.right; x++) {
      if (x < 0 || y < 0 || x >= kCanvasSize || y >= kCanvasSize) continue;
      if (mask != null && mask[y * kCanvasSize + x] == 0) continue;
      double t;
      if (radial) {
        t = math.sqrt((x - cx) * (x - cx) + (y - cy) * (y - cy)) / maxR;
      } else {
        final tx = area.w <= 1 ? 0.0 : (x - area.x) / (area.w - 1);
        final ty = area.h <= 1 ? 0.0 : (y - area.y) / (area.h - 1);
        t = (tx + ty) / 2.0;
      }
      var c = lerpColor(from, to, t.clamp(0.0, 1.0));
      if (pal != null) c = snapToPalette(c, pal);
      writeCell(pixels, x, y, c);
      n++;
    }
  }
  return n;
}
