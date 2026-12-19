part of 'pixel_skin_painter.dart';

/// 64×64 RGBA 像素缓冲，支持硬边填色（无抗锯齿）。
class PixelBuffer {
  /// [size] 为宽度；披风用 64×32 时传 [height] = 32，皮肤用默认 64×64。
  PixelBuffer([this.size = 64, int? height])
      : height = height ?? size,
        _data = Uint8List(size * (height ?? size) * 4);

  final int size;
  final int height;
  final Uint8List _data;

  /// 写一个像素（越界忽略）。
  void set(int x, int y, ui.Color color) {
    if (x < 0 || y < 0 || x >= size || y >= height) return;
    final i = (y * size + x) * 4;
    final v = color.toARGB32();
    _data[i] = (v >> 16) & 0xFF;
    _data[i + 1] = (v >> 8) & 0xFF;
    _data[i + 2] = v & 0xFF;
    _data[i + 3] = (v >> 24) & 0xFF;
  }

  /// 读一个像素；越界返回 null（用于噪声/描边这类需要回读的处理）。
  ui.Color? get(int x, int y) {
    if (x < 0 || y < 0 || x >= size || y >= height) return null;
    final i = (y * size + x) * 4;
    return ui.Color.fromARGB(
        _data[i + 3], _data[i], _data[i + 1], _data[i + 2]);
  }

  /// 填一个矩形色块（硬边）。
  void fill(int x, int y, int w, int h, ui.Color color) {
    for (var row = y; row < y + h; row++) {
      for (var col = x; col < x + w; col++) {
        set(col, row, color);
      }
    }
  }

/// 颜色变暗（用于腿中央条纹的暗部，豆包脚本的 RED_DK）。
  static ui.Color darken(ui.Color c, [double factor = 0.72]) {
    final v = c.toARGB32();
    final a = (v >> 24) & 0xFF;
    final r = ((v >> 16) & 0xFF) * factor;
    final g = ((v >> 8) & 0xFF) * factor;
    final bl = (v & 0xFF) * factor;
    return ui.Color(
      (a << 24) |
          (r.round().clamp(0, 255) << 16) |
          (g.round().clamp(0, 255) << 8) |
          bl.round().clamp(0, 255),
    );
  }

  /// 按比例提亮（保持色相）：每个通道乘以 [factor]，超出上限就钳住。
  ///
  /// 与 [lighten] 的区别：[lighten] 是「朝白色混」，会把深色的色相洗掉
  /// （#2E1B0C 混 34% 白 → #75685F 的灰）；这里是「调亮」，深棕还是深棕。
  /// 光照本来就该这样算，皮肤里的深色皮革/头发用它才不会变成灰板。
  static ui.Color scale(ui.Color c, double factor) {
    final v = c.toARGB32();
    final a = (v >> 24) & 0xFF;
    int ch(int s) => (((v >> s) & 0xFF) * factor).round().clamp(0, 255);
    return ui.Color(
      (a << 24) | (ch(16) << 16) | (ch(8) << 8) | ch(0),
    );
  }

  /// 颜色变亮（按比例向白色靠近）。
  static ui.Color lighten(ui.Color c, [double factor = 0.25]) {
    final v = c.toARGB32();
    final a = (v >> 24) & 0xFF;
    int up(int ch) => (ch + (255 - ch) * factor).round().clamp(0, 255);
    return ui.Color(
      (a << 24) |
          (up((v >> 16) & 0xFF) << 16) |
          (up((v >> 8) & 0xFF) << 8) |
          up(v & 0xFF),
    );
  }

  /// 编码为 PNG 字节。
  Future<Uint8List> toPng() async => encodeRgbaToPng(_data, size, height);

  /// 复制一份当前像素（调试逐层导出用）。
  Uint8List snapshotBytes() => Uint8List.fromList(_data);
}

/// 把 RGBA 字节编码成 PNG。给 [PixelBuffer.toPng] 和逐层调试导出共用。
Future<Uint8List> encodeRgbaToPng(Uint8List rgba, int width, int height) async {
  final completer = Completer<ui.Image>();
  ui.decodeImageFromPixels(
    rgba,
    width,
    height,
    ui.PixelFormat.rgba8888,
    completer.complete,
  );
  final image = await completer.future;
  final data = await image.toByteData(format: ui.ImageByteFormat.png);
  if (data == null) throw StateError('PNG 编码失败');
  return Uint8List.sublistView(data);
}

/// 绘制过程中的一帧快照。
class SkinDebugFrame {
  SkinDebugFrame(this.name, this.width, this.height, this.rgba);

  final String name;
  final int width;
  final int height;
  final Uint8List rgba;

  Future<Uint8List> toPng() => encodeRgbaToPng(rgba, width, height);
}

/// 逐层导出开关。
///
/// 为什么需要它：脸上出现一条不该有的像素时（比如「脸中轴一列比相邻列亮一档」），
/// 靠读代码只能一路猜「是哪个 pass 写的」，因为脸有 base → 发冠 → 眼睛 → 眉毛/鼻/
/// 嘴 → 眼型轮廓 → 发型 → 面罩 七个写入阶段，任何一个都可能写进那一格。
/// 打开这个开关后，每个阶段结束都复制一份缓冲区，按顺序导出成 PNG，
/// 那条线第一次出现的那一帧就是元凶，不用再猜。
///
/// 默认关闭：`_snap` 里只有一次 bool 判断，生产路径零开销。
bool debugPasses = false;

/// 最近一次绘制的逐层快照（按写入顺序）。只在 [debugPasses] 为真时累积。
final List<SkinDebugFrame> debugFrames = [];

void _snap(String name, PixelBuffer b) {
  if (!debugPasses) return;
  debugFrames.add(
      SkinDebugFrame(name, b.size, b.height, b.snapshotBytes()));
}
