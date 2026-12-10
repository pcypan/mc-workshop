// 量化「内层色阶改乘算提亮」能修掉多少漂移。
//
// 做法：不修改 painter，直接在各部件的声明色上算 ShadeRamp（含 multiplyUp 变体），
// 用 forLight(FaceLight.front) 取值，对比它相对声明色的亮度倍数。
// 这与 painter 内层铺底的真实取值路径一致（_drawLegs/_drawArms/_drawBody）。
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/launcher/pixel_skin_painter.dart';

double _lumOf(ui.Color c) =>
    0.2126 * (c.r * 255) + 0.7152 * (c.g * 255) + 0.0722 * (c.b * 255);

ui.Color _hex(String h) {
  var s = h.replaceFirst('#', '');
  return ui.Color(0xFF000000 |
      (int.parse(s.substring(0, 2), radix: 16) << 16) |
      (int.parse(s.substring(2, 4), radix: 16) << 8) |
      int.parse(s.substring(4, 6), radix: 16));
}

void main() {
  test('色阶提亮策略对比', () async {
    final raw = jsonDecode(File('tools/character_recipes.json').readAsStringSync()) as List;
    final colors = <String>{};
    for (final item in raw) {
      final map = (item as Map)['recipe'] as Map<String, dynamic>;
      final pal = (map['palette'] as Map?)?.cast<String, dynamic>() ?? const {};
      String? res(Object? v) {
        if (v is! String || v.isEmpty || v == 'none' || v == 'auto') return null;
        if (v.startsWith('#')) return v;
        final hex = pal[v];
        return hex is String ? hex : null;
      }
      for (final k in ['body', 'arms', 'legs']) {
        final h = res((map[k] as Map?)?['base']);
        if (h != null) colors.add(h);
      }
    }
    final list = colors.toList()..sort();
    print('内层基色去重后 ${list.length} 个纯色值（与配方无关），逐色比较三套策略：\n');

    // 策略 A：默认 5 阶（当前）
    // 策略 B：固定 multiplyUp
    // 策略 C：_garmentRamp（含 lum<0.28 保护），最贴近现有成熟路径
    double ratioOf(ui.Color base, ShadeRamp Function(ui.Color) make) {
      final bl = _lumOf(base);
      if (bl <= 0) return 1;
      return _lumOf(make(base).forLight(FaceLight.front)) / bl;
    }

    final rows = <(String, double, double, double, double)>[];
    for (final h in list) {
      final c = _hex(h);
      final bl = _lumOf(c);
      final a = ratioOf(c, (b) => ShadeRamp(b));
      final b = ratioOf(c, (b) => ShadeRamp(b, multiplyUp: true));
      final c3 = ratioOf(c, (b) => _garmentRampProbe(b, 5));
      rows.add((h, bl, a, b, c3));
    }
    rows.sort((x, y) => x.$2.compareTo(y.$2));
    print('  hex       L      A默认   B乘算   C garment');
    for (final r in rows) {
      print('  ${r.$1}  ${r.$2.toStringAsFixed(1).padLeft(5)}  '
          '${r.$3.toStringAsFixed(2)}x   ${r.$4.toStringAsFixed(2)}x   ${r.$5.toStringAsFixed(2)}x');
    }

    void stat(String label, double Function((String, double, double, double, double)) f) {
      final v = rows.map(f).toList()..sort();
      String q(double p) => v[((v.length - 1) * p).floor()].toStringAsFixed(2);
      final over = v.where((e) => e > 1.35).length;
      print('$label  p10=${q(.1)} 中位=${q(.5)} p90=${q(.9)} max=${q(1)}  '
          '超1.35x=${over}/${v.length}');
    }

    print('');
    stat('A 默认 ', (r) => r.$3);
    stat('B 乘算 ', (r) => r.$4);
    stat('C 裁衣 ', (r) => r.$5);
  });
}

// _garmentRamp 是私有函数，这里照抄一份最小实现用于探测（逻辑与源码一致）。
ShadeRamp _garmentRampProbe(ui.Color base, int steps) {
  if (_lum(base) < 0.28) {
    return ShadeRamp(base,
        levels: const [0.52, 0.72, 0.86, 1.00, 1.34], multiplyUp: true);
  }
  switch (steps) {
    case 1:
      return ShadeRamp(base, levels: const [1.00]);
    case 2:
      return ShadeRamp(base, levels: const [0.55, 1.00]);
    case 3:
      return ShadeRamp(base, levels: const [0.58, 1.00, 1.48]);
    case 4:
      return ShadeRamp(base, levels: const [0.52, 0.72, 1.10, 1.45]);
    case 6:
      return ShadeRamp(base, levels: const [0.46, 0.58, 0.76, 1.00, 1.30, 1.62]);
    default:
      return ShadeRamp(base);
  }
}

double _lum(ui.Color c) => math.max(0.0, math.min(1.0, _lumOf(c) / 255));
