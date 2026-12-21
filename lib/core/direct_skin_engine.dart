/// AI 直绘的 **ops 执行器（Dart 侧）**。
///
/// 和 Python 的 `tools/dsl_skin.py` 逐像素等价——这条等价不是"看起来一样"，
/// 是被 [tools/direct_skin_engine_test.dart] 逐字节比对过的（7 份 IR，
/// 关掉任何一处取整/越界规则的宽容度都会立刻红）。
///
/// 架构位置：模型只写 IR（spec 或 ops），渲染只有这一份。Python 侧是开发和
/// 对拍用的宿主，Dart 侧是 App 里真正跑的那一份，两边吃同一个 JSON。
///
/// 为什么不用 `skia` / `ui.Picture` 去画：这套东西是**逐像素烧进 UV 图集**的，
/// 抗锯齿、混叠、坐标半像素全都是错误源。只能一个像素一个像素 set。
library;

import 'dart:typed_data';

import 'skin_uv_layout.dart';

/// 一次直绘的结果：RGBA8888 像素 + 画布尺寸。
///
/// 不直接给 PNG 字节：PNG 编码器 Python 和 Flutter 引擎不是同一个，
/// 字节必然不同，能承诺的只有像素。入库前再走 [encodeRgbaToPng]。
class DirectPaint {
  const DirectPaint(this.rgba, this.width, this.height);

  final Uint8List rgba;
  final int width;
  final int height;

  /// 非透明像素占比。校验器用它判断"这图是不是空的"。
  double get coverage {
    var solid = 0;
    for (var i = 3; i < rgba.length; i += 4) {
      if (rgba[i] != 0) solid++;
    }
    return width * height == 0 ? 0 : solid / (width * height);
  }
}

/// ops IR 的执行器。无状态，纯函数。
class DirectSkinEngine {
  DirectSkinEngine._();

  /// 把一份 IR（`{'canvas':[w,h], 'vars':{...}, 'ops':[...]}`）画成像素。
  ///
  /// [spec] 直接来自 `jsonDecode`，不要事先转成强类型对象——IR 是模型产物，
  /// 结构一定会有意外，宁可在这里带上"第几条 op 出错"的信息崩，也别静默画歪。
  static DirectPaint render(Map<String, dynamic> spec) {
    final canvasSpec = (spec['canvas'] as List?) ?? const [64, 64];
    final w = (canvasSpec[0] as num).toInt();
    final h = (canvasSpec[1] as num).toInt();

    final env = <String, int>{};
    final vars = spec['vars'] as Map<String, dynamic>?;
    if (vars != null) {
      vars.forEach((k, v) => env[k] = _parseHex(v as String));
    }

    final ops = spec['ops'] as List;
    final cv = _Canvas(w, h);
    for (var i = 0; i < ops.length; i++) {
      final op = ops[i] as Map<String, dynamic>;
      try {
        _apply(cv, op, env);
      } catch (e) {
        throw StateError('第 ${i + 1} 条 op 出错（$op）：$e');
      }
    }
    return DirectPaint(cv.px, w, h);
  }

  static void _apply(_Canvas cv, Map<String, dynamic> op, Map<String, int> env) {
    final kind = op['op'] as String;
    switch (kind) {
      case 'fill_face':
        final r = _rect(op['block'] as String, op['face'] as String);
        cv.fill(r.x, r.y, r.w, r.h, _col(op['color'], env));
      case 'face_rect':
        final r = _rect(op['block'] as String, op['face'] as String);
        final dx = (op['dx'] as num?)?.toInt() ?? 0;
        final dy = (op['dy'] as num?)?.toInt() ?? 0;
        // w/h 缺省是"从 dx/dy 到面边界"，不是整个面宽——这条默认值最容易抄错。
        final ww = (op['w'] as num?)?.toInt() ?? (r.w - dx);
        final hh = (op['h'] as num?)?.toInt() ?? (r.h - dy);
        cv.fill(r.x + dx, r.y + dy, ww, hh, _col(op['color'], env));
      case 'face_clear':
        final r = _rect(op['block'] as String, op['face'] as String);
        cv.clear(r.x, r.y, r.w, r.h);
      case 'clear':
        cv.clear(_i(op['x']), _i(op['y']), _i(op['w']), _i(op['h']));
      case 'face_set':
        final r = _rect(op['block'] as String, op['face'] as String);
        cv.set(r.x + _i(op['dx']), r.y + _i(op['dy']),
            _col(op['color'], env));
      case 'fill':
        cv.fill(_i(op['x']), _i(op['y']), _i(op['w']), _i(op['h']),
            _col(op['color'], env));
      case 'set':
        cv.set(_i(op['x']), _i(op['y']), _col(op['color'], env));
      default:
        throw ArgumentError('未知原语：$kind');
    }
  }

  static int _i(Object? v) => (v as num).toInt();

  /// 块名 → 面的矩形。`o_` 前缀表示外层。**只查这一张 UV 表**。
  static ({int x, int y, int w, int h}) _rect(String block, String face) {
    final isOuter = block.startsWith('o_');
    final part = isOuter ? block.substring(2) : block;
    final f = SkinFaceWire.parse(face);
    if (f == null) throw ArgumentError('未知面：$face');
    return skinFaceRect(part, f, outer: isOuter);
  }

  static int _parseHex(String s) {
    var t = s.startsWith('#') ? s.substring(1) : s;
    if (t.length == 6) t = 'FF$t';
    return int.parse(t, radix: 16);
  }

  /// 颜色表达式：`"#RRGGBB"` / 命名色 / `{"shade":[c,k]}` / `{"mix":[a,b,t]}`。
  /// 可嵌套——这是模型唯一的"算色"手段，不支持嵌套就没法做阴影叠阴影。
  static int _col(Object? expr, Map<String, int> env) {
    if (expr is String) {
      if (expr.startsWith('#')) return _parseHex(expr);
      switch (expr) {
        case 'white':
          return 0xFFFFFFFF;
        case 'black':
          return 0xFF000000;
      }
      final v = env[expr];
      if (v == null) throw ArgumentError('未知颜色：$expr');
      return v;
    }
    if (expr is Map) {
      final sh = expr['shade'];
      if (sh is List) return _shade(_col(sh[0], env), (sh[1] as num).toDouble());
      final mx = expr['mix'];
      if (mx is List) {
        return _mix(_col(mx[0], env), _col(mx[1], env),
            (mx[2] as num).toDouble());
      }
    }
    throw ArgumentError('看不懂的颜色表达式：$expr');
  }

  /// 乘明度系数，保色相。截断取整（不是四舍五入），和 Python `int()` 对齐。
  static int _shade(int c, double k) {
    int ch(int v) {
      final x = (v * k).toInt();
      return x < 0 ? 0 : (x > 255 ? 255 : x);
    }

    return 0xFF000000 |
        (ch((c >> 16) & 0xFF) << 16) |
        (ch((c >> 8) & 0xFF) << 8) |
        ch(c & 0xFF);
  }

  static int _mix(int a, int b, double t) {
    int ch(int i) {
      final av = (a >> i) & 0xFF;
      final bv = (b >> i) & 0xFF;
      return (av + (bv - av) * t).toInt();
    }

    return 0xFF000000 | (ch(16) << 16) | (ch(8) << 8) | ch(0);
  }
}

/// 逐像素画布。越界写静默丢弃——`face_rect` 靠这个做"溢出到正面"（冠峰/鳍），
/// 报错会把合法用法一起禁掉。
class _Canvas {
  _Canvas(this.w, this.h) : px = Uint8List(w * h * 4);

  final int w;
  final int h;
  final Uint8List px;

  void set(int x, int y, int c) {
    if (x < 0 || y < 0 || x >= w || y >= h) return;
    final i = (y * w + x) * 4;
    px[i] = (c >> 16) & 0xFF;
    px[i + 1] = (c >> 8) & 0xFF;
    px[i + 2] = c & 0xFF;
    px[i + 3] = (c >> 24) & 0xFF;
  }

  void fill(int x, int y, int ww, int hh, int c) {
    for (var j = 0; j < hh; j++) {
      for (var i = 0; i < ww; i++) {
        set(x + i, y + j, c);
      }
    }
  }

  void clear(int x, int y, int ww, int hh) => fill(x, y, ww, hh, 0);
}
