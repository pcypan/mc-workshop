/// 皮肤生成链路的「第二个模型」：图像模型（image / 多模态）通道。
///
/// 背景：配方模型（LLM）只读文字，同一角色的配色会飘 —— 钢铁侠被写成棕色、
/// 初音被写成灰绿，都是实测复现过的。文字模型没有「看过」这个角色，只能靠
/// 训练里的先验猜颜色。
///
/// 图像模型则真的「看过」，所以这里让它先画一张角色立绘，再从立绘里把主色
/// 采出来，作为硬约束回填给配方模型。它不直接产出 64×64 贴图 —— 文生图出来
/// 的是透视立绘，不是 UV 布局，直接当皮肤会全身错位；取色是它能稳妥贡献的
/// 那一部分信息。
///
/// 整条通道是**可选增强**：没配图像模型、接口报错、取色失败，一律返回 null，
/// 配方照旧往下走，绝不阻断主流程。
library;

import 'dart:typed_data';
import 'dart:ui' as ui;

import 'image_api.dart';

/// 图像模型采到的配色。
class SkinImagePalette {
  const SkinImagePalette({
    required this.swatches,
    required this.width,
    required this.height,
  });

  /// 主色，按占比从大到小，形如 `#B3151C`，最多 [maxSwatches] 个。
  final List<String> swatches;
  final int width;
  final int height;

  static const int maxSwatches = 8;

  bool get isEmpty => swatches.isEmpty;

  /// 回填给配方模型的约束句。写成英文，跟扩写后的描述同一语言环境，
  /// 避免中英混排把 JSON 输出带跑偏。
  String toPromptClause() {
    if (isEmpty) return '';
    return 'Reference palette sampled from an official-looking illustration of '
        'this character (hex, most dominant first): ${swatches.join(', ')}. '
        'Use these exact hues as the primary body/garment colors; do not '
        'substitute a different shade family.';
  }

  @override
  String toString() => 'SkinImagePalette(${swatches.join(",")})';
}

/// 用图像模型画一张角色立绘并采样主色。
///
/// [cfg] 为空、参数不全、网络/鉴权失败、解码失败、取色为空 —— 全部返回 null。
/// 调用方据此决定要不要把 [SkinImagePalette.toPromptClause] 拼进提示词。
Future<SkinImagePalette?> samplePaletteFromImageModel(
  ImageApiConfig cfg,
  String description, {
  String negativePrompt = 'text, watermark, logo, multiple characters, '
      'side view, back view, cropped head, photorealistic background',
  Duration timeout = const Duration(seconds: 150),
}) async {
  if (!cfg.configured || cfg.t2iModel.trim().isEmpty) return null;
  final desc = description.trim();
  if (desc.isEmpty) return null;

  final prompt = _buildPrompt(desc);
  Uint8List png;
  try {
    png = await ImageApiClient(timeout: timeout).textToImage(
      cfg,
      prompt,
      negativePrompt: negativePrompt,
    );
  } catch (_) {
    return null;
  }
  return paletteFromPng(png);
}

String _buildPrompt(String desc) {
  return 'Full body front-facing character reference sheet of $desc, '
      'standing straight, arms slightly away from torso, centered, '
      'flat cel-shaded colors, clean solid block shading, no gradients, '
      'plain white background, full body visible from head to feet, '
      'game character design sheet style';
}

/// 从 PNG 字节里采样主色。纯本地，不外发。
///
/// 采样策略刻意简单：
/// 1. 按面积网格抽样（不逐像素，大图也不慢）；
/// 2. 丢掉接近纯白/纯黑的背景像素与低饱和像素（皮肤配色需要的是有色的块）；
/// 3. 按 RGB 距离做贪心聚类，簇内取均值，按像素数排序。
///
/// 结果稳定可复现（无随机），便于写测试。
Future<SkinImagePalette?> paletteFromPng(
  Uint8List png, {
  int gridTarget = 96,
  int maxSwatches = SkinImagePalette.maxSwatches,
}) async {
  if (png.isEmpty) return null;
  ui.Image? image;
  ByteData? data;
  try {
    final codec = await ui.instantiateImageCodec(png);
    final frame = await codec.getNextFrame();
    image = frame.image;
    data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
  } catch (_) {
    return null;
  }
  if (data == null) return null;
  final w = image.width;
  final h = image.height;
  if (w <= 0 || h <= 0) return null;

  final px = data.buffer.asUint8List();
  final step = (w > h ? w : h) ~/ gridTarget < 1 ? 1 : (w > h ? w : h) ~/ gridTarget;

  final sums = <_Cluster>[];
  for (var y = step ~/ 2; y < h; y += step) {
    for (var x = step ~/ 2; x < w; x += step) {
      final i = (y * w + x) * 4;
      if (i + 3 >= px.length) continue;
      final r = px[i], g = px[i + 1], b = px[i + 2], a = px[i + 3];
      if (a < 200) continue;
      if (!_isColorful(r, g, b)) continue;
      _absorb(sums, r, g, b, _kMergeSq);
    }
  }
  image.dispose();
  if (sums.isEmpty) return null;

  sums.sort((a, b) => b.count.compareTo(a.count));
  final out = <String>[];
  for (final c in sums) {
    if (out.length >= maxSwatches) break;
    // 太小的簇是抗锯齿边缘，不是真实色块。
    if (c.count < 3) continue;
    final hex = _hex(c.r, c.g, c.b);
    // 同色系去重：金色甲面上那点细微渐变会被切成七八个簇，若照单全收，
    // 名额会被一个色系吃光，真正的对比色（钢铁侠的红）反而挤不进来。
    if (out.any((s) => _hexDistance(s, hex) < _kMinSeparation * _kMinSeparation)) {
      continue;
    }
    out.add(hex);
  }
  // 多样性筛太狠时按占比补齐，保证永远有可用配色。
  if (out.length < 3) {
    for (final c in sums) {
      if (out.length >= 3) break;
      if (c.count < 3) continue;
      final hex = _hex(c.r, c.g, c.b);
      if (out.contains(hex)) continue;
      out.add(hex);
    }
  }
  if (out.isEmpty) return null;
  return SkinImagePalette(swatches: out, width: w, height: h);
}

/// 聚类合并阈值（RGB 距离的平方）。26 太细，实测一张钢铁侠立绘会被切成
/// 八个同色系的金色簇、红色一个都进不来；44 能把同一色系的细微明暗并掉。
const int _kMergeSq = 44 * 44;

/// 选色时两条配色之间的最小 RGB 距离。保证「主色 + 对比色」而不是「八种金」。
const int _kMinSeparation = 72;

int _hexDistance(String a, String b) {
  int ch(String s, int i) => int.parse(s.substring(1 + i * 2, 3 + i * 2), radix: 16);
  final dr = ch(a, 0) - ch(b, 0);
  final dg = ch(a, 1) - ch(b, 1);
  final db = ch(a, 2) - ch(b, 2);
  return (dr * dr + dg * dg + db * db);
}

/// 背景白、描边黑、以及近灰的像素都不要：它们不携带角色配色信息，
/// 留下来会把「白色背景」当成主色，反而把角色色挤掉。
bool _isColorful(int r, int g, int b) {
  final max = r > g ? (r > b ? r : b) : (g > b ? g : b);
  final min = r < g ? (r < b ? r : b) : (g < b ? g : b);
  final sat = max - min;
  if (sat < 24) return false; // 近灰
  if (max > 243 && sat < 40) return false; // 近白
  if (max < 28) return false; // 近黑
  return true;
}

void _absorb(List<_Cluster> clusters, int r, int g, int b, int dist) {
  for (final c in clusters) {
    if (c.distanceTo(r, g, b) <= dist) {
      c.add(r, g, b);
      return;
    }
  }
  clusters.add(_Cluster(r, g, b));
}

class _Cluster {
  _Cluster(this.r, this.g, this.b) : count = 1;

  int r;
  int g;
  int b;
  int count;

  void add(int nr, int ng, int nb) {
    final n = count + 1;
    r = ((r * count) + nr) ~/ n;
    g = ((g * count) + ng) ~/ n;
    b = ((b * count) + nb) ~/ n;
    count = n;
  }

  double distanceTo(int nr, int ng, int nb) {
    final dr = (r - nr).toDouble();
    final dg = (g - ng).toDouble();
    final db = (b - nb).toDouble();
    return dr * dr + dg * dg + db * db;
  }
}

String _hex(int r, int g, int b) {
  String two(int v) => v.clamp(0, 255).toRadixString(16).padLeft(2, '0');
  return '#${two(r)}${two(g)}${two(b)}'.toUpperCase();
}
