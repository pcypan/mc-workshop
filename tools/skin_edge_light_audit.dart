// 评估「edgeLight 改为渲染侧按主体明度自动判定」对既有配方的影响。
//
// **这是对已否决方案的证据留档（2026-12-10），不要再照着它去实施。**
//
// 背景：208 个配方里模型从未写过 edgeLight=false，所以此前 16 个近白主体
// 一直开着边缘反光。曾尝试把判定从提示词移到渲染侧（「明度 0.80+ 就关」），
// 本脚本就是那次尝试的审计。
//
// **实测结论：方案否决。** 会命中这条规则（外层衣色明度 0.80+ 且当前开着
// 反光）的配方共 24 份，强制关掉后——
//   改善 2 / 变差 9 / 持平 13
// 决定性证据是「层次」这一列：24 份里 **18 份的相邻像素亮度差下降**。
// 反光的设计意图正是增加层次，把它关掉后层次普遍变低，说明前提就不成立——
// 近白主体上的反光并没有如预期那样「糊成白框」，它仍在增加明暗过渡。
//
// 另有几份出现相反结果，说明这条判据高度不稳定：
//   · Shrine Maiden 死白 6.8% → 2.0%（改善）；
//   · Webline Dusk 层次 31.4 → 27.5（明显变差）；
//   · Onmyo Starweaver 在早先一版判定里死白 2 → 95，本版复现不出来。
// 同一规则在几乎相同的配方上给出矛盾结果，不能用。
//
// 结论：明度阈值这一条判据太粗糙，不足以决定 edgeLight。维持现状——
// 槽位保留、默认 true、不进渲染侧。
//
// 口径说明：
//   · nearWhiteRatio —— 外层区域里「接近纯白(>=240)」的像素占比，越低越好；
//   · bandContrast —— 外层区域的相邻像素亮度差均值，越高越好。
//   只看图的上半部分（头+躯干），因为反光画在那里，下半张会稀释信号。
//
// 用法：flutter test tools/skin_edge_light_audit.dart
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';

import 'package:mc_localizer_flutter/core/skin_recipe.dart';
import 'package:mc_localizer_flutter/launcher/pixel_skin_painter.dart';

const List<String> _sources = [
  'tools/character_recipes.json',
  'tools/builtin_recipes.json',
  'tools/demo_recipes.json',
  'tools/stress_recipes.json',
];

void main() {
  test('edgeLight 自动判定对近白主体的影响审计', () async {
    final rows = <_Row>[];

    for (final src in _sources) {
      final raw = jsonDecode(File(src).readAsStringSync()) as List<dynamic>;
      for (final item in raw) {
        final map = ((item as Map)['recipe'] as Map).cast<String, dynamic>();
        final before = SkinRecipe.fromJson(map);
        // 方案已否决，因此这里不再调 normalizeRenderFields（那会变成测一个
        // 不存在的行为）。改为手工构造「强制关掉反光」的对照组：
        // 这正是当初那次尝试等价于做的事。
        final after = _withEdgeLight(before, false);

        // 只在「当前开着反光、且外层衣色近白」的配方上看影响，
        // 也就是当初会被这条规则命中的那批。
        if (!before.outer.edgeLight) continue;
        final hex = _jacketHex(before);
        final lum = hex == null ? null : _lum(hex);
        if (lum == null || lum < 0.80) continue;

        final mb = await _metrics(before);
        final ma = await _metrics(after);
        rows.add(_Row(before.name, mb, ma));
      }
    }

    // ignore: avoid_print
    print('=== edgeLight 自动判定影响审计 ===');
    // ignore: avoid_print
    print('被改动（关掉反光）的配方：${rows.length} 份\n');

    var whiter = 0;
    var flat = 0;
    var richer = 0;
    for (final r in rows) {
      final dWhite = r.after.nearWhiteRatio - r.before.nearWhiteRatio;
      final dContrast = r.after.bandContrast - r.before.bandContrast;
      // 死白减少 -> 好处；层次提升 -> 好处
      final good = (dWhite < -0.005) || (dContrast > 1.0);
      final bad = (dWhite > 0.005) || (dContrast < -1.0);
      final tag = good && !bad
          ? '改善'
          : (bad && !good ? '变差' : '持平');
      if (tag == '改善') {
        richer++;
      } else if (tag == '变差') {
        whiter++;
      } else {
        flat++;
      }
      // ignore: avoid_print
      print('${tag.padRight(3)} ${r.name.padRight(26)} '
          '死白 ${(r.before.nearWhiteRatio * 100).toStringAsFixed(1)}% → '
          '${(r.after.nearWhiteRatio * 100).toStringAsFixed(1)}%   '
          '层次 ${r.before.bandContrast.toStringAsFixed(1)} → '
          '${r.after.bandContrast.toStringAsFixed(1)}');
    }

    // ignore: avoid_print
    print('\n合计：改善 $richer / 变差 $whiter / 持平 $flat');
    // ignore: avoid_print
    print('（"死白"指外层区域接近纯白的像素占比，越低越好；'
        '"层次"指相邻像素亮度差均值，越高越好）');
  }, timeout: const Timeout(Duration(minutes: 10)));
}

class _Row {
  _Row(this.name, this.before, this.after);
  final String name;
  final _Metrics before;
  final _Metrics after;
}

/// 复制配方并强制设定 edgeLight，用于构造对照组。
SkinRecipe _withEdgeLight(SkinRecipe r, bool on) {
  final json = r.toJson();
  (json['outer'] as Map<String, dynamic>)['edgeLight'] = on;
  return SkinRecipe.fromJson(json);
}

/// 取外层衣色的实际 hex：jacket 可能是色名也可能直写 hex。
String? _jacketHex(SkinRecipe r) {
  final j = r.outer.jacket;
  if (j == 'none') return null;
  if (j.startsWith('#')) return j;
  final key = (j == 'auto' || j == 'base') ? r.body.base : j;
  return r.palette[key] ?? r.palette['base'];
}

/// 与渲染器 _lumOf 同口径（0.299/0.587/0.114）。
double? _lum(String hex) {
  var h = hex.trim();
  if (!h.startsWith('#')) return null;
  h = h.substring(1);
  if (h.length == 8) h = h.substring(2);
  if (h.length != 6) return null;
  final v = int.tryParse(h, radix: 16);
  if (v == null) return null;
  return (0.299 * ((v >> 16) & 0xFF) +
          0.587 * ((v >> 8) & 0xFF) +
          0.114 * (v & 0xFF)) /
      255;
}

class _Metrics {
  const _Metrics({required this.nearWhiteRatio, required this.bandContrast});
  final double nearWhiteRatio;
  final double bandContrast;
}

/// 只看外层（上两层）区域：反光画在那里，身体内层不受影响。
/// 用全图会稀释信号——内层像素本来就不带反光。
Future<_Metrics> _metrics(SkinRecipe r) async {
  final png = await paintPixelSkin(r);
  final codec = await ui.instantiateImageCodec(png);
  final img = (await codec.getNextFrame()).image;
  final data = await img.toByteData(format: ui.ImageByteFormat.rawRgba);
  final w = img.width, h = img.height;
  final d = data!;

  double lum(int x, int y) {
    final i = (y * w + x) * 4;
    return 0.299 * d.getUint8(i) +
        0.587 * d.getUint8(i + 1) +
        0.114 * d.getUint8(i + 2);
  }

  int alpha(int x, int y) => d.getUint8((y * w + x) * 4 + 3);

  // 外层区域：头部(0-31行)与躯干(16-47行)，即图的上半部分。
  // 64×64 皮肤的上半张是头+身体+四肢外层，下半张是腿部与脚。
  var opaque = 0;
  var nearWhite = 0;
  var sum = 0.0;
  var n = 0;
  for (var y = 0; y < h ~/ 2; y++) {
    for (var x = 1; x < w; x++) {
      if (alpha(x, y) <= 8 || alpha(x - 1, y) <= 8) continue;
      opaque++;
      final l = lum(x, y);
      if (l >= 240) nearWhite++;
      sum += (l - lum(x - 1, y)).abs();
      n++;
    }
  }
  return _Metrics(
    nearWhiteRatio: opaque == 0 ? 0 : nearWhite / opaque,
    bandContrast: n == 0 ? 0 : sum / n,
  );
}
