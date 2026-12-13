// 皮肤图像质量体检：逐张统计颜色数、明度分桶覆盖、不透明覆盖率、
// 相邻像素明度跳变率、**面内透明洞**，并标出可疑图（画崩/过暗/过空/漏画）。
//
// 用法：
//   flutter test tools/skin_quality_audit.dart
//
// 输出一份按可疑度排序的报告到 build/skin_quality_report.txt。
// 判定依据：
//   * 颜色数 < 20        —— 色阶没生效或大面积纯色
//   * 明度桶 < 4         —— 层次不足，整张压缩在一个明度区间
//   * 不透明覆盖率 < 8%  —— 主体缺失（UV 坐标画错位置）
//   * 不透明覆盖率 > 70% —— 外层把整张 UV 都铺满了，内层细节必然全被遮住
//     （标准人形皮肤 UV 占位本身就有 46.9%，带外层配件到 60% 属正常，
//      阈值必须踩在「明显异常」而不是「正常偏满」上）
//   * 平均明度 < 0.12    —— 过暗，游戏里看不出细节
//   * 平均明度 > 0.92    —— 过亮，白成一片
//   * 面内透明洞 > 0     —— 标准 UV 的某个面内部有透明像素
//
// 「面内透明洞」这条是从同类工具 SkinForge 的 audit.py 借来的判据。
// 它为什么重要：整体覆盖率正常不代表每个面都画满了。8×12 的躯干正面只要
// 中间漏了一列没填（比如腰带图案按错坐标），游戏里就是一个能看穿的洞，
// 而整图覆盖率只掉几个百分点，前面所有判据都不会报警。
// 这是「局部缺陷被全局平均掩盖」的典型，必须按面单独查。
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';

class _Stats {
  _Stats(this.name, this.colors, this.buckets, this.coverage, this.edge,
      this.meanLum, this.flags,
      [this.holes = 0, this.holeFaces = const []]);
  final String name;
  final int colors;
  final int buckets;
  final double coverage;
  final double edge;
  final double meanLum;
  final List<String> flags;

  /// 面内透明洞总数（被洞覆盖的像素数）。
  final int holes;

  /// 有洞的面名清单，最多记 4 个，便于定位。
  final List<String> holeFaces;

  @override
  String toString() =>
      '${name.padRight(34)} 色$colors'.padRight(44) +
      ' 桶$buckets'.padRight(8) +
      ' 覆盖${(coverage * 100).toStringAsFixed(0)}%'.padRight(12) +
      ' 跳变${(edge * 100).toStringAsFixed(0)}%'.padRight(12) +
      ' 均明${meanLum.toStringAsFixed(2)}'.padRight(10) +
      (flags.isEmpty ? '' : ' ⚠ ${flags.join(" / ")}');
}

/// 标准人形 UV 的「内层面」清单：面名 + 矩形。
///
/// 只查内层，不查叠加层（hat / jacket / sleeve / pants）。理由：叠加层
/// 天然是**部分覆盖**的设计——hat 可能只画帽檐两行、jacket 可能只画前襟，
/// 其余保持透明让内层透出来。把叠加层当「必须画满」来查会 100% 误报。
///
/// 内层则相反：六面都是必须画满的。头、躯干、四肢的每个面漏一块，
/// 游戏里就是一个能看穿的洞。
const List<List<dynamic>> _innerFaces = [
  ['头·正', 8, 8, 8, 8],
  ['头·背', 24, 8, 8, 8],
  ['头·右', 0, 8, 8, 8],
  ['头·左', 16, 8, 8, 8],
  ['头·顶', 8, 0, 8, 8],
  ['头·底', 16, 0, 8, 8],
  ['躯干·正', 20, 20, 8, 12],
  ['躯干·背', 32, 20, 8, 12],
  ['躯干·右', 16, 20, 4, 12],
  ['躯干·左', 28, 20, 4, 12],
  ['躯干·顶', 20, 16, 8, 4],
  ['躯干·底', 28, 16, 8, 4],
  ['右臂·正', 44, 20, 4, 12],
  ['右臂·背', 52, 20, 4, 12],
  ['右臂·右', 40, 20, 4, 12],
  ['右臂·左', 48, 20, 4, 12],
  ['右臂·顶', 44, 16, 4, 4],
  ['右臂·底', 48, 16, 4, 4],
  ['左臂·正', 36, 52, 4, 12],
  ['左臂·背', 44, 52, 4, 12],
  ['左臂·右', 32, 52, 4, 12],
  ['左臂·左', 40, 52, 4, 12],
  ['左臂·顶', 36, 48, 4, 4],
  ['左臂·底', 40, 48, 4, 4],
  ['右腿·正', 4, 20, 4, 12],
  ['右腿·背', 12, 20, 4, 12],
  ['右腿·右', 0, 20, 4, 12],
  ['右腿·左', 8, 20, 4, 12],
  ['右腿·顶', 4, 16, 4, 4],
  ['右腿·底', 8, 16, 4, 4],
  ['左腿·正', 20, 52, 4, 12],
  ['左腿·背', 28, 52, 4, 12],
  ['左腿·右', 16, 52, 4, 12],
  ['左腿·左', 24, 52, 4, 12],
  ['左腿·顶', 20, 48, 4, 4],
  ['左腿·底', 24, 48, 4, 4],
];

/// 统计内层各面的透明洞。
///
/// 判据：面内透明像素占该面面积的比例超过 [tolerance]，就记这个面有洞。
///
/// 为什么用比例而不是「一个透明像素就算」：像素皮肤有合法的透明边角——
/// 比如靴口的锯齿、披风挂点的镂空。容忍度给到 8%，只抓「明显漏画」
/// （漏掉一整列/一整行通常就是 12%~50%）。
///
/// 返回 (洞像素总数, 有洞的面名列表)。
(int, List<String>) _findHoles(Uint8List px, int w, int h) {
  var total = 0;
  final faces = <String>[];
  for (final f in _innerFaces) {
    final name = f[0] as String;
    final x0 = f[1] as int, y0 = f[2] as int;
    final fw = f[3] as int, fh = f[4] as int;
    var transparent = 0;
    var area = 0;
    for (var y = y0; y < y0 + fh && y < h; y++) {
      for (var x = x0; x < x0 + fw && x < w; x++) {
        area++;
        if (px[(y * w + x) * 4 + 3] < 200) transparent++;
      }
    }
    if (area == 0) continue;
    final ratio = transparent / area;
    if (ratio > 0.08) {
      total += transparent;
      if (faces.length < 4) faces.add('$name(${(ratio * 100).round()}%)');
    }
  }
  return (total, faces);
}

Future<_Stats> _audit(String path) async {
  final name = path.split(RegExp(r'[/\\]')).last;
  final bytes = File(path).readAsBytesSync();
  final codec = await ui.instantiateImageCodec(bytes);
  final frame = await codec.getNextFrame();
  final img = frame.image;
  final data = await img.toByteData(format: ui.ImageByteFormat.rawRgba);
  final px = data!.buffer.asUint8List();
  final w = img.width, h = img.height;

  final colors = <int>{};
  final buckets = List<int>.filled(10, 0);
  final lum = Float64List(w * h);
  var opaque = 0;
  var lumSum = 0.0;

  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      final i = (y * w + x) * 4;
      final a = px[i + 3];
      final r = px[i], g = px[i + 1], b = px[i + 2];
      if (a < 200) continue;
      opaque++;
      colors.add((a << 24) | (r << 16) | (g << 8) | b);
      final l = (0.2126 * r + 0.7152 * g + 0.0722 * b) / 255.0;
      lum[y * w + x] = l;
      lumSum += l;
      final bi = (l * 10).floor().clamp(0, 9);
      buckets[bi]++;
    }
  }

  // 水平相邻明度跳变：只统计两个都不透明的像素对。
  var pairs = 0, jumps = 0;
  for (var y = 0; y < h; y++) {
    for (var x = 0; x + 1 < w; x++) {
      final a0 = px[(y * w + x) * 4 + 3];
      final a1 = px[(y * w + x + 1) * 4 + 3];
      if (a0 < 200 || a1 < 200) continue;
      pairs++;
      if ((lum[y * w + x] - lum[y * w + x + 1]).abs() > 0.05) jumps++;
    }
  }

  final covered = buckets.where((c) => c >= (opaque * 0.005)).length;
  final coverage = opaque / (w * h);
  final meanLum = opaque == 0 ? 0.0 : lumSum / opaque;
  final edge = pairs == 0 ? 0.0 : jumps / pairs;

  // 颜色下限必须跟着渲染器的限色策略走，否则会成片误报。
  //
  // v1.7.44 起渲染层加了 colorLimit（默认 12）：整图挑 12 个代表色后逐像素
  // 吸附，实测每张皮肤色数精确落在 12~17 之间。旧下限（皮肤 20 色）是限色
  // 之前的标定，限色上线后 250 个文件被整批判成「颜色过少」——那是判据
  // 过时，不是皮肤画崩。真正的判据是「有没有走色阶」而不是「色数够不够多」：
  // 2–8 色说明还在纯色平涂，这才是要抓的问题。
  //
  // 皮肤 10 / 披风 8：两者都远低于 colorLimit=12，只有色阶完全失效才会触发。
  final isCape = name.endsWith('_cape.png');
  final minColors = isCape ? 8 : 10;

  final flags = <String>[];
  if (colors.length < minColors) flags.add('颜色过少');
  if (covered < 4) flags.add('层次不足');
  if (coverage < 0.08) flags.add('主体缺失');
  // 「整图不透明像素占比」的上限判据必须跟着外层画法重标。
  //
  // v1.7.43 定的是 0.70，那时外层壳几乎全是六面全填，覆盖率中位数 81~87%，
  // 0.70 确实能把「衣服糊成一块」的挑出来。v1.7.46 把外层改成 outline/open/
  // sleeve 四种镂空画法后，覆盖率整体下移，250 张实测 min 60 / p25 72 /
  // 中位 73 / p75 77 / max 79——0.70 低于中位数，等于把大半库存判成异常，
  // 219 张误报就是这么来的。
  //
  // 现在的上限 0.85：只有外层彻底不分层（四画法全退化成 full 且内层也填满）
  // 才会越过。这一项只做提示，不进断言——真正抓「糊成一块」的是
  // skin_visual_check.dart 里的「外层盖满」外观判据，它按外层 UV 单独算，
  // 和这里的整图占比不是一回事。
  if (coverage > 0.85) flags.add('外层盖满');
  if (meanLum < 0.12) flags.add('过暗');
  if (meanLum > 0.92) flags.add('过亮');

  // 披风是 64×32 的另一套 UV，和皮肤的面布局完全不同，不能套用同一张面表。
  // 这里只对 64×64 的皮肤本体查面内透明洞。
  var holes = 0;
  var holeFaces = const <String>[];
  if (!isCape && w == 64 && h == 64) {
    final r = _findHoles(px, w, h);
    holes = r.$1;
    holeFaces = r.$2;
    if (holes > 0) flags.add('面内透明洞');
  }

  return _Stats(name, colors.length, covered, coverage, edge, meanLum, flags,
      holes, holeFaces);
}

void main() {
  test('皮肤图像质量体检', () async {
    final dir = Directory('assets/builtin_skins');
    final files = dir
        .listSync()
        .whereType<File>()
        .where((f) => f.path.endsWith('.png'))
        .toList()
      ..sort((a, b) => a.path.compareTo(b.path));

    final all = <_Stats>[];
    for (final f in files) {
      all.add(await _audit(f.path));
    }

    final skins = all.where((s) => !s.name.endsWith('_cape.png')).toList();
    final flagged = skins.where((s) => s.flags.isNotEmpty).toList();

    final buf = StringBuffer();
    buf.writeln('皮肤图像质量体检报告');
    buf.writeln('=' * 100);
    buf.writeln('皮肤本体 ${skins.length} 张，披风 ${all.length - skins.length} 张');
    if (skins.isNotEmpty) {
      final avgColors =
          skins.map((s) => s.colors).reduce((a, b) => a + b) / skins.length;
      final avgBuckets =
          skins.map((s) => s.buckets).reduce((a, b) => a + b) / skins.length;
      final avgEdge =
          skins.map((s) => s.edge).reduce((a, b) => a + b) / skins.length;
      buf.writeln('平均颜色数 ${avgColors.toStringAsFixed(1)}'
          ' · 平均明度桶 ${avgBuckets.toStringAsFixed(2)}'
          ' · 平均跳变率 ${(avgEdge * 100).toStringAsFixed(1)}%');
    }
    buf.writeln();
    buf.writeln('⚠ 可疑 ${flagged.length} 张');
    for (final s in flagged) {
      buf.writeln('  $s');
      if (s.holeFaces.isNotEmpty) {
        buf.writeln('      洞所在面: ${s.holeFaces.join(", ")}');
      }
    }
    buf.writeln();
    buf.writeln('全部明细');
    buf.writeln('-' * 100);
    for (final s in all) {
      buf.writeln(s);
    }

    File('build/skin_quality_report.txt')
      ..createSync(recursive: true)
      ..writeAsStringSync(buf.toString());

    // ignore: avoid_print
    print(buf.toString());

    // 疑似画崩的（主体缺失 / 过暗 / 过亮）必须为零，否则说明配方有问题。
    final broken = flagged
        .where((s) =>
            s.flags.contains('主体缺失') ||
            s.flags.contains('过暗') ||
            s.flags.contains('过亮'))
        .toList();
    expect(broken, isEmpty, reason: '有皮肤画崩: $broken');
  }, timeout: const Timeout(Duration(minutes: 10)));
}
