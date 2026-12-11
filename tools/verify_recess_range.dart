// 量化 `outer.recess` 的真实观感收益，给「补判据」提供数据依据。
//
// 背景（2026-12-11）：`recess` 在 208 份开发期配方里 **100% 缺失**，
// schema 示例里又写死成 `recess":1.9`，正文没有任何一句判据，
// 所以模型要么照抄 1.9，要么不写（走 `RecipeOuter.fromJson` 的默认 1.9）。
//
// 它不像 `shading`（恒 ramp，无取值空间）—— 1.0 与 2.0 画出来真的不一样，
// 源码注释里有四组对照（1.9 让头部邻差 +43%、躯干 +56%）。
// 所以先量化：不同 recess 档位下，真实配方组的层次指标怎么走。
//
// 指标与之前工具保持一致：面上相邻像素亮度差 > 24 的占比（"层次"）。
// **口径坑**：相邻像素差的中位数恒为 0（64×64 里过半相邻对属色块内部），
// 所以必须用「差值 > 24 的占比」，不能用均值。
//
// 用法：flutter test tools/verify_recess_range.dart
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/skin_recipe.dart';
import 'package:mc_localizer_flutter/launcher/pixel_skin_painter.dart';

const List<String> _sources = [
  'tools/character_recipes.json',
  'tools/builtin_recipes.json',
  'tools/demo_recipes.json',
];

/// 待测档位。1.0 = 历史行为；1.9 = 当前默认；2.4 = 越过源码注释的告警线。
const List<double> _levels = [1.0, 1.3, 1.6, 1.9, 2.4];

/// 外层可见面（四部件）。只统计这些面，因为 recess 只作用在外层壳上。
const Map<String, List<int>> _outerFaces = {
  'head': [40, 0, 8, 8],
  'body': [16, 20, 8, 12],
  'rightArm': [40, 20, 4, 12],
  'leftArm': [32, 52, 4, 12],
  'rightLeg': [0, 20, 4, 12],
  'leftLeg': [16, 52, 4, 12],
};

List<SkinRecipe> _loadAll() {
  final out = <SkinRecipe>[];
  for (final s in _sources) {
    final f = File(s);
    if (!f.existsSync()) continue;
    final list = jsonDecode(f.readAsStringSync()) as List;
    for (final e in list) {
      final m = (e as Map)['recipe'];
      if (m is Map<String, dynamic>) {
        try {
          out.add(SkinRecipe.fromJson(m));
        } catch (_) {}
      }
    }
  }
  return out;
}

Future<Uint8List> _paintWith(SkinRecipe base, double recess) async {
  final json = base.toJson();
  final outer = json['outer'] as Map<String, dynamic>;
  outer['recess'] = recess;
  return paintPixelSkin(SkinRecipe.fromJson(json));
}

/// 面上相邻像素亮度差 > 24 的占比（%）。
double _layer(Uint8List png, List<int> box) {
  final px = _decode(png);
  if (px == null) return 0;
  var total = 0;
  var hits = 0;
  for (var y = box[1]; y < box[1] + box[3]; y++) {
    for (var x = box[0]; x < box[0] + box[2]; x++) {
      final l1 = _lum(px, x, y);
      if (x + 1 < box[0] + box[2]) {
        final l2 = _lum(px, x + 1, y);
        total++;
        if ((l1 - l2).abs() > 24) hits++;
      }
      if (y + 1 < box[1] + box[3]) {
        final l2 = _lum(px, x, y + 1);
        total++;
        if ((l1 - l2).abs() > 24) hits++;
      }
    }
  }
  return total == 0 ? 0 : hits * 100.0 / total;
}

double _lum(List<int> px, int x, int y) {
  final o = (y * 64 + x) * 4;
  return 0.2126 * px[o] + 0.7152 * px[o + 1] + 0.0722 * px[o + 2];
}

/// 极简 PNG 解码（仅支持我们自己 encode 出的 8 位 RGBA / RGB）。
List<int>? _decode(Uint8List png) {
  var pos = 8;
  var w = 0, h = 0, colorType = 0;
  final idat = BytesBuilder();
  while (pos < png.length) {
    final len = (png[pos] << 24) |
        (png[pos + 1] << 16) |
        (png[pos + 2] << 8) |
        png[pos + 3];
    final type = String.fromCharCodes(png.sublist(pos + 4, pos + 8));
    final data = png.sublist(pos + 8, pos + 8 + len);
    if (type == 'IHDR') {
      w = (data[0] << 24) | (data[1] << 16) | (data[2] << 8) | data[3];
      h = (data[4] << 24) | (data[5] << 16) | (data[6] << 8) | data[7];
      colorType = data[9];
    } else if (type == 'IDAT') {
      idat.add(data);
    } else if (type == 'IEND') {
      break;
    }
    pos += 12 + len;
  }
  final raw = zlib.decode(idat.takeBytes());
  final ch = colorType == 6 ? 4 : 3;
  final stride = w * ch;
  final out = Uint8List(w * h * 4);
  final prev = Uint8List(stride);
  var rp = 0;
  for (var y = 0; y < h; y++) {
    final filter = raw[rp++];
    final line = Uint8List(stride);
    for (var i = 0; i < stride; i++) {
      final x = raw[rp++];
      final a = i >= ch ? line[i - ch] : 0;
      final b = prev[i];
      final c = i >= ch ? prev[i - ch] : 0;
      var v = x;
      switch (filter) {
        case 1:
          v = x + a;
        case 2:
          v = x + b;
        case 3:
          v = x + ((a + b) >> 1);
        case 4:
          final p = a + b - c;
          final pa = (p - a).abs();
          final pb = (p - b).abs();
          final pc = (p - c).abs();
          v = x + (pa <= pb && pa <= pc ? a : (pb <= pc ? b : c));
      }
      line[i] = v & 0xFF;
    }
    for (var x = 0; x < w; x++) {
      final o = (y * w + x) * 4;
      out[o] = line[x * ch];
      out[o + 1] = line[x * ch + 1];
      out[o + 2] = line[x * ch + 2];
      out[o + 3] = ch == 4 ? line[x * ch + 3] : 255;
    }
    prev.setAll(0, line);
  }
  return out;
}

void main() {
  test('recess 档位量化对比', () async {
    final recs = _loadAll();
    // ignore: avoid_print
    print('配方 ${recs.length} 份，档位 $_levels');
    final sums = <double, double>{};
    for (final lv in _levels) {
      sums[lv] = 0;
    }
    var used = 0;
    for (final r in recs) {
      final perLevel = <double, double>{};
      for (final lv in _levels) {
        final png = await _paintWith(r, lv);
        var acc = 0.0;
        for (final box in _outerFaces.values) {
          acc += _layer(png, box);
        }
        perLevel[lv] = acc / _outerFaces.length;
        sums[lv] = sums[lv]! + perLevel[lv]!;
      }
      used++;
    }
    // 逐像素差异：确认这两个档位是不是真的改了图（若完全一样，
    // 说明 recess 在当前渲染路径下根本不生效，那就更该直接锁定）。
    final diffPx = <String, int>{};
    for (final r in recs.take(30)) {
      final a = _decode(await _paintWith(r, 1.0));
      final b = _decode(await _paintWith(r, 1.9));
      if (a == null || b == null) continue;
      var n = 0;
      for (var i = 0; i < a.length; i += 4) {
        if (a[i] != b[i] || a[i + 1] != b[i + 1] || a[i + 2] != b[i + 2]) n++;
      }
      diffPx['d'] = (diffPx['d'] ?? 0) + n;
    }
    // ignore: avoid_print
    print('\n前 30 份配方 recess 1.0 vs 1.9 的差异像素总数：${diffPx['d'] ?? 0}');

    // ignore: avoid_print
    print('\n外层平均层次（%）按 recess 档位：');
    for (final lv in _levels) {
      // ignore: avoid_print
      print('  recess=${lv.toStringAsFixed(1)}  '
          '${(sums[lv]! / used).toStringAsFixed(2)}%');
    }
  }, timeout: const Timeout(Duration(minutes: 20)));
}
