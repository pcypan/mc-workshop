part of 'pixel_skin_painter.dart';

/// 在矩形区域 [x,y,w,h] 内叠加像素纹样。
///
/// 纹样是配方表达力里缺得最狠的一块：纯色分区画不出格纹衬衫、条纹 T 恤、
/// 菱形鳞甲、波点裙，而这些恰恰是角色辨识度的主要来源。实现上只叠加一种
/// 颜色，周期 [scale] 以像素为单位，[mirror] 为真时按区域宽度镜像横坐标，
/// 保证正面/背面花纹左右对称——不对称的花纹一眼就能看出是机器乱填的。
///
/// 取值：none / stripeH（横条）/ stripeV（竖条）/ checker（棋盘）/
/// plaid（格纹，交叉处压暗）/ dots（波点）/ diamond（菱形）/ hem（下摆一圈）。
void applyPattern(
  PixelBuffer b,
  int x,
  int y,
  int w,
  int h,
  String kind,
  ui.Color color,
  int scale, {
  bool mirror = false,
}) {
  if (kind.isEmpty || kind == 'none' || w <= 0 || h <= 0) return;
  final s = scale < 1 ? 1 : (scale > 6 ? 6 : scale);
  final plaid = kind == 'plaid';
  final shadow = PixelBuffer.darken(color, 0.72);
  for (var row = 0; row < h; row++) {
    for (var col = 0; col < w; col++) {
      final cx = mirror ? w - 1 - col : col;
      final bandRow = (row ~/ s) % 2 == 1;
      final bandCol = (cx ~/ s) % 2 == 1;
      var hit = false;
      var dark = false;
      if (kind == 'stripeH') {
        hit = bandRow;
      } else if (kind == 'stripeV') {
        hit = bandCol;
      } else if (kind == 'checker') {
        hit = ((cx ~/ s) + (row ~/ s)) % 2 == 1;
      } else if (plaid) {
        hit = bandRow || bandCol;
        dark = bandRow && bandCol;
      } else if (kind == 'dots') {
        // 每 (s+1) 像素落一个点，留出底色间隙。
        hit = cx % (s + 1) == 1 && row % (s + 1) == 1;
      } else if (kind == 'diamond') {
        // 错位菱形鳞甲：上下排菱形左右错开一半，读起来像鳞片叠压，
        // 而不是整齐的铆钉格。2px 尺度上画不出尖角，胜在密排后像锁甲。
        final period = 2 * s;
        final shift = (row ~/ period) % 2 == 0 ? 0 : s;
        final mx = (cx + shift) % period;
        final my = row % period;
        hit = (mx - s).abs() + (my - s).abs() <= s - 1;
      } else if (kind == 'hem') {
        hit = row >= h - s;
      }
      if (hit) b.set(x + col, y + row, dark ? shadow : color);
    }
  }
}

/// 叠加确定性噪声，打破大块纯色区域的死平感。
///
/// 真实手绘皮肤之所以耐看，很大程度因为每个色面里都有极轻微的明度抖动
/// （布料纤维、金属反光、皮肤纹理）。实测我们生成的皮肤每张只有 8–12 种
/// 颜色，而真实皮肤有 124–672 种——大部分差值就来自这种微抖动。
///
/// 实现要求可复现：同一个配方每次生成必须完全一致，否则皮肤「每次都不一样」
/// 会让人无法接受。所以这里用坐标哈希而不是随机数——(x,y,salt) 决定抖动值，
/// 与运行时机无关。
///
/// 幅度刻意很小（默认 ±7% 明度）：够打破平涂，又不至于看成噪点或脏色。
/// 只作用于 [x,y,w,h] 内已不透明的像素，不会把透明区染上颜色。
void applyNoise(
  PixelBuffer b,
  int x,
  int y,
  int w,
  int h, {
  double amount = 0.07,
  int salt = 0,
}) {
  if (amount <= 0) return;
  for (var row = 0; row < h; row++) {
    for (var col = 0; col < w; col++) {
      final px = x + col, py = y + row;
      final cur = b.get(px, py);
      if (cur == null) continue;
      // 只抖动不透明像素；半透明（外层衣物边角）保持原样，避免出现脏边。
      if (((cur.toARGB32() >> 24) & 0xFF) < 200) continue;
      // 坐标哈希：确定性，同一坐标永远得到同一个值。
      //
      // **按 2×2 取整后再哈希**，让四个像素共用同一个抖动值。旧版逐像素
      // 独立抖动，等于在每一档色阶上撒细盐：一档 0.55 会被抹成
      // 0.55/0.56/0.57/0.58… 十几个近似色，人眼分不出，只读成「糊」和
      // 「磨砂塑料」。按 2×2 成块后同样的抖动读作「材质颗粒」（像素画里
      // 常见的 checker 纹理），既保留质感又不打乱色阶。
      final n = _coordHash(px ~/ 2, py ~/ 2, salt);
      // 覆盖率：块级抽稀（见 kSkinNoiseCoverage）。用另一套 salt 单独掷骰，
      // 保证「抖哪些块」与「抖多少」互不相关，否则会退化成有规律的图案。
      // 抽样用与 2×2 分块相同的坐标，四像素共命运，不会出现半块抖半块不抖。
      if (_coordHash(px ~/ 2, py ~/ 2, salt + 977) > _noiseCoverage) continue;
      // 映射到 [-1, 1]，多数坐标落在 0 附近，形成自然抖动而非均匀噪点。
      final delta = (n - 0.5) * 2 * amount;
      b.set(px, py,
          delta >= 0 ? PixelBuffer.lighten(cur, delta) : PixelBuffer.darken(cur, 1 + delta));
    }
  }
}

/// 确定性坐标哈希，返回 0..1 的小数。
///
/// 用整数混合（而非 sin/fract 那种浮点杂凑），保证跨平台一致——
/// 同一配方在 Windows / 测试环境生成的皮肤必须字节相同。
/// 一个颜色的感知明度（0..1），与 _strokeSeams / 体检脚本用同一套权重。
double _lumOf(ui.Color c) {
  final v = c.toARGB32();
  return (0.299 * ((v >> 16) & 0xFF) +
          0.587 * ((v >> 8) & 0xFF) +
          0.114 * (v & 0xFF)) /
      255;
}

/// 像素缓冲里某矩形区域的平均明度（只算不透明像素）；全透明返回 -1。
///
/// 用于「眼睛要相对脸部拉开明度」这类自适应判断：必须在脸部底色画完之后
/// 才调，读到的才是真实脸色（含色阶与噪声）。
double _regionLum(PixelBuffer b, int x, int y, int w, int h) {
  var sum = 0.0;
  var n = 0;
  for (var yy = y; yy < y + h; yy++) {
    for (var xx = x; xx < x + w; xx++) {
      final c = b.get(xx, yy);
      if (c == null) continue;
      if (((c.toARGB32() >> 24) & 0xFF) < 200) continue;
      sum += _lumOf(c);
      n++;
    }
  }
  return n == 0 ? -1 : sum / n;
}

double _coordHash(int x, int y, int salt) {
  var h = (x * 374761393 + y * 668265263 + salt * 2147483647) & 0xFFFFFFFF;
  h = ((h ^ (h >> 13)) * 1274126177) & 0xFFFFFFFF;
  h = h ^ (h >> 16);
  return (h & 0xFFFFFF) / 16777215.0;
}

/// 把一块矩形擦成全透明（用于头盔挖眼睛窗口）。
void _clearRect(PixelBuffer b, int x, int y, int w, int h) {
  for (var row = y; row < y + h; row++) {
    for (var col = x; col < x + w; col++) {
      b.set(col, row, const ui.Color(0x00000000));
    }
  }
}
