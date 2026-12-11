// rampSteps 4 / 5 / 6 三档的量化对比（全链路，分层部位）。
//
// ## 为什么不能只用 skin_inner_ramp_audit.dart
//
// 那个工具比的是「现状 5 阶 vs 按 steps 取阶」两版，只回答「该不该让内层
// 感知 rampSteps」。但它有两个盲区，本次要补上：
//
//   1. **只看了内层**。`rampSteps` 同时驱动三个色阶源：
//        · `_garmentRamp`（外层衣裳 + 头部配件的亮色分支）
//        · `_headGearRamp`（头部配件，暗色走专用分支、亮色委托 _garmentRamp）
//        · `_innerSkinRamp`（躯干/手臂/腿的内层）
//      三者对 4/5/6 的覆盖完全不同：外层 4 阶是 `[0.52,0.72,1.10,1.45]`、
//      5 阶是默认 `[0.46,0.70,1.00,1.32,1.62]`、6 阶是
//      `[0.46,0.58,0.76,1.00,1.30,1.62]`。只看内层会漏掉另外两个。
//   2. **没做 4/5/6 的横向对比**，只有「改前 vs 改后」两个点。
//
// ## 三档的语义差异（这是判断的基准，不是感觉）
//
// | steps | 外层 levels | 内层实际用的 | 说明 |
// |---|---|---|---|
// | 4 | [0.52,0.72,1.10,1.45] | 恒定 5 阶 | 外层 4 档，跨度更宽 |
// | 5 | [0.46,0.70,1.00,1.32,1.62]（默认） | 恒定 5 阶 | 基准 |
// | 6 | [0.46,0.58,0.76,1.00,1.30,1.62] | lum>=0.60 才 6 阶 | 暗部多一档 |
//
// **注意 5 阶不是 4 阶的「多加一档」**：4 阶末端 1.45 比 5 阶末端 1.62 更保守，
// 起点 0.52 比 0.46 更保守。它是「用 4 个档位铺满稍窄的区间」，
// 和 5 阶覆盖的明度范围并不相同。这正是必须实测而不能推演的原因。
//
// ## 指标（沿用项目已定的口径，不另发明）
//
//   · 层次 = 相邻不透明像素对，亮度差 > 24 的占比。**不能用中位数（恒为 0）**。
//   · 近白 = 三通道均 >=240 的占比（查是否糊成白块）。
//   · 色数 = 去重色数（colorLimit 是否仍生效）。
//   · 分区：inner（躯干/四肢内层面）、outer（外套面）、head（头部正面）。
//
// 用法：flutter test tools/verify_ramp_steps_456.dart
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/skin_recipe.dart';
import 'package:mc_localizer_flutter/launcher/pixel_skin_painter.dart';

const List<String> _sources = [
  'tools/character_recipes.json',
  'tools/builtin_recipes.json',
  'tools/demo_recipes.json',
];

/// 内层可见面（与 skin_inner_ramp_audit.dart 同源，取自 kVisibleSurfaces）。
const Map<String, List<int>> _innerFaces = {
  'body.front': [20, 20, 28, 32],
  'body.back': [32, 20, 40, 32],
  'armR.front': [44, 20, 48, 32],
  'armL.front': [36, 52, 40, 64],
  'legR.front': [4, 20, 8, 32],
  'legL.front': [20, 52, 24, 64],
};

/// 外层面（overlay 比内层外扩 0.5 格）。
const Map<String, List<int>> _outerFaces = {
  'body.front': [20, 36, 28, 48],
  'body.back': [32, 36, 40, 48],
  'armR.front': [44, 36, 48, 48],
  'armL.front': [52, 52, 56, 64],
  'legR.front': [4, 36, 8, 48],
  'legL.front': [4, 52, 8, 64],
};

/// 头部正面 8×8。
const List<int> _headFront = [8, 8, 16, 16];

class _Img {
  _Img(this.w, this.h, this.rgba);
  final int w, h;
  final Uint8List rgba;
  int _i(int x, int y) => (y * w + x) * 4;
  bool opaque(int x, int y) => rgba[_i(x, y) + 3] >= 8;
  double lum(int x, int y) {
    final i = _i(x, y);
    return 0.299 * rgba[i] + 0.587 * rgba[i + 1] + 0.114 * rgba[i + 2];
  }

  int distinctColors() {
    final s = <int>{};
    for (var i = 0; i < rgba.length; i += 4) {
      if (rgba[i + 3] < 8) continue;
      s.add((rgba[i] << 16) | (rgba[i + 1] << 8) | rgba[i + 2]);
    }
    return s.length;
  }

  double nearWhite() {
    var n = 0, t = 0;
    for (var i = 0; i < rgba.length; i += 4) {
      if (rgba[i + 3] < 8) continue;
      t++;
      if (rgba[i] >= 240 && rgba[i + 1] >= 240 && rgba[i + 2] >= 240) n++;
    }
    return t == 0 ? 0 : n / t;
  }

  double bandIn(Map<String, List<int>> faces) {
    var s = 0, p = 0;
    for (final r in faces.values) {
      for (var y = r[1]; y < r[3]; y++) {
        for (var x = r[0]; x < r[2] - 1; x++) {
          if (!opaque(x, y) || !opaque(x + 1, y)) continue;
          p++;
          if ((lum(x, y) - lum(x + 1, y)).abs() > 24) s++;
        }
      }
    }
    return p == 0 ? 0 : s / p;
  }

  double bandHead() => bandIn({'head': _headFront});

  /// 内层面上「暗部像素」占比（亮度 < 0.45）。
  ///
  /// **这个指标是本次定论的关键**：6 阶相对 5 阶的真差异是把暗部色阶
  /// 从 `[0.46,0.70]` 两档拆成 `[0.46,0.58,0.76]` 三档，而**暗部档不走
  /// `capLighten` 的夹**（`lv<=1.0` 直接返回）。所以：
  ///   · 若 6 阶收益来自暗部拆档 → 收益应随「暗部像素占比」上升，与主色明度无关
  ///   · 若收益来自别的（档位边界挪动噪音）→ 应与暗部占比无相关
  /// 这一条能直接判死「lum>=0.60 门槛」的理论依据是否成立。
  double darkShare() {
    var dark = 0, total = 0;
    for (final r in _innerFaces.values) {
      for (var y = r[1]; y < r[3]; y++) {
        for (var x = r[0]; x < r[2]; x++) {
          if (!opaque(x, y)) continue;
          total++;
          if (lum(x, y) / 255.0 < 0.45) dark++;
        }
      }
    }
    return total == 0 ? 0 : dark / total;
  }
}

Future<_Img> _decode(List<int> b) async {
  final c = await ui.instantiateImageCodec(Uint8List.fromList(b));
  final f = await c.getNextFrame();
  final d = await f.image.toByteData(format: ui.ImageByteFormat.rawRgba);
  final out = _Img(f.image.width, f.image.height, d!.buffer.asUint8List());
  f.image.dispose();
  return out;
}

/// 一份配方的四项指标。
class _M {
  _M(this.layersInner, this.layersOuter, this.layersHead, this.nearWhite,
      this.colors, this.darkShare);
  final double layersInner, layersOuter, layersHead, nearWhite, darkShare;
  final int colors;
}

void main() {
  test('rampSteps 4/5/6 全链路量化对比', () async {
    final recipes = <Map<String, dynamic>>[];
    for (final src in _sources) {
      for (final item in jsonDecode(File(src).readAsStringSync()) as List) {
        final m = Map<String, dynamic>.from(item as Map);
        // 不同源文件里配方可能在 'recipe' 键下
        recipes.add(m['recipe'] is Map
            ? Map<String, dynamic>.from(m['recipe'] as Map)
            : m);
      }
    }
    // ignore: avoid_print
    print('样本 ${recipes.length} 份配方\n');

    // 关键：按「主色明度」分桶。深色主色的 capLighten 紧，6 阶的第 6 档会被
    // 夹到几乎与第 5 档同色 —— 这正是旧结论里 6 阶只在 lum>=0.60 才有效的理由。
    // 不按明度分层看，会得出「6 阶平均而言一般般」这种没信息的结论。
    final buckets = <String, List<Map<String, dynamic>>>{
      '暗 L<0.30': [],
      '中 0.30-0.40': [],
      '中 0.40-0.50': [],
      '中 0.50-0.60': [],
      '亮 0.60-0.70': [],
      '亮 L>=0.70': [],
    };
    var noLum = 0;
    for (final r in recipes) {
      final lum = _baseLum(r);
      if (lum == null) {
        noLum++;
        continue;
      }
      if (lum < 0.30) {
        buckets['暗 L<0.30']!.add(r);
      } else if (lum < 0.40) {
        buckets['中 0.30-0.40']!.add(r);
      } else if (lum < 0.50) {
        buckets['中 0.40-0.50']!.add(r);
      } else if (lum < 0.60) {
        buckets['中 0.50-0.60']!.add(r);
      } else if (lum < 0.70) {
        buckets['亮 0.60-0.70']!.add(r);
      } else {
        buckets['亮 L>=0.70']!.add(r);
      }
    }
    // 取不到明度的必须报出来，否则「桶全空」会被误读成「渲染全失败」
    // ignore: avoid_print
    print('分桶：${buckets.entries.map((e) => '${e.key}=${e.value.length}').join(' / ')}'
        ' / 无明度 $noLum\n');

    // 每档 steps 的结果，按桶聚合
    final results = <String, Map<int, List<_M>>>{};
    for (final bucket in buckets.keys) {
      results[bucket] = {4: [], 5: [], 6: []};
    }

    var done = 0;
    for (final entry in buckets.entries) {
      for (final raw in entry.value) {
        for (final steps in [4, 5, 6]) {
          final j = Map<String, dynamic>.from(raw);
          final outer = Map<String, dynamic>.from(j['outer'] as Map? ?? {});
          outer['rampSteps'] = steps;
          j['outer'] = outer;
          try {
            final png = await paintPixelSkin(SkinRecipe.fromJson(j));
            final img = await _decode(png);
            results[entry.key]![steps]!.add(_M(
              img.bandIn(_innerFaces),
              img.bandIn(_outerFaces),
              img.bandHead(),
              img.nearWhite(),
              img.distinctColors(),
              img.darkShare(),
            ));
          } catch (_) {}
        }
        done++;
        if (done % 40 == 0) {
          // ignore: avoid_print
          print('  $done/${recipes.length}');
        }
      }
    }

    // ignore: avoid_print
    print('\n${'桶'.padRight(14)} ${'steps'.padLeft(5)} '
        '${'内层层次%'.padLeft(10)} ${'外层层次%'.padLeft(10)} '
        '${'头部层次%'.padLeft(10)} ${'近白%'.padLeft(8)} ${'色数'.padLeft(7)} ${'n'.padLeft(5)}');

    for (final bucket in buckets.keys) {
      final set = results[bucket]!;
      for (final steps in [4, 5, 6]) {
        final ms = set[steps]!;
        if (ms.isEmpty) continue;
        double avg(double Function(_M) f) =>
            ms.map(f).reduce((a, b) => a + b) / ms.length;
        // ignore: avoid_print
        print('${bucket.padRight(14)} ${steps.toString().padLeft(5)} '
            '${(avg((m) => m.layersInner) * 100).toStringAsFixed(2).padLeft(10)} '
            '${(avg((m) => m.layersOuter) * 100).toStringAsFixed(2).padLeft(10)} '
            '${(avg((m) => m.layersHead) * 100).toStringAsFixed(2).padLeft(10)} '
            '${(avg((m) => m.nearWhite) * 100).toStringAsFixed(2).padLeft(8)} '
            '${(avg((m) => m.colors.toDouble())).toStringAsFixed(1).padLeft(7)} '
            '${ms.length.toString().padLeft(5)}');
      }
      // ignore: avoid_print
      print('');
    }

    // 逐配方胜负：以 5 阶为基准，比较 4 / 6 单份是否更好
    // ignore: avoid_print
    print('── 逐配方胜负（以内层层次为判据，基准 = 5 阶）');
    for (final bucket in buckets.keys) {
      final set = results[bucket]!;
      final n = set[5]!.length;
      if (n == 0) continue;
      for (final steps in [4, 6]) {
        var win = 0, lose = 0, tie = 0;
        for (var i = 0; i < n; i++) {
          final a = set[steps]![i].layersInner;
          final b = set[5]![i].layersInner;
          if (a > b + 0.0005) {
            win++;
          } else if (a < b - 0.0005) {
            lose++;
          } else {
            tie++;
          }
        }
        // ignore: avoid_print
        print('  ${bucket.padRight(14)} $steps vs 5:  '
            '改善 $win / 退化 $lose / 持平 $tie   (n=$n)');
      }
    }

    // ── 决定性验证：6 阶的收益是否随「暗部像素占比」上升 ──
    //
    // 如果 6 阶的真收益来自「暗部从 2 档拆成 3 档」，那收益应该跟着暗部
    // 占比走；如果跟着主色明度走，说明那是 `capLighten` 的副作用而不是拆档收益。
    // 实测「明度桶给出互相矛盾的结论」（0.40-0.50 好、0.50-0.60 差），
    // 本身就说明明度不是真变量 —— 这个分析就是来定案的。
    // ignore: avoid_print
    print('\n── 决定性验证：6 阶收益 vs 暗部像素占比（跨全部 196 份，不看明度桶）');
    final all = <(double dark, double gain)>[];
    for (final bucket in buckets.keys) {
      final set = results[bucket]!;
      for (var i = 0; i < set[5]!.length; i++) {
        final m5 = set[5]![i];
        final m6 = set[6]![i];
        all.add((m5.darkShare, (m6.layersInner - m5.layersInner) * 100));
      }
    }
    final darkBuckets = <String, List<double>>{
      '暗部<10%': [], '10-25%': [], '25-40%': [], '40-60%': [], '>=60%': [],
    };
    for (final (d, g) in all) {
      final k = d < 0.10
          ? '暗部<10%'
          : d < 0.25
              ? '10-25%'
              : d < 0.40
                  ? '25-40%'
                  : d < 0.60
                      ? '40-60%'
                      : '>=60%';
      darkBuckets[k]!.add(g);
    }
    // ignore: avoid_print
    print('${'暗部占比'.padRight(12)} ${'平均收益pp'.padLeft(12)} ${'改善/退化'.padLeft(12)} n');
    darkBuckets.forEach((k, gs) {
      if (gs.isEmpty) return;
      final avg = gs.reduce((a, b) => a + b) / gs.length;
      final w = gs.where((g) => g > 0.05).length;
      final l = gs.where((g) => g < -0.05).length;
      // ignore: avoid_print
      print('${k.padRight(12)} ${avg.toStringAsFixed(2).padLeft(12)} '
          '${'$w/$l'.padLeft(12)} ${gs.length}');
    });
  }, timeout: const Timeout(Duration(minutes: 20)));
}

/// 取配方的内层主色明度，用于分桶。
///
/// **不能只看 `body.base`**：真实配方里 `body.base` 经常是材质名 `'cloth'`
/// 而不是 hex（项目记忆里记过这条），直接 `int.parse` 会全失败 →
/// 所有配方落不进任何桶（我第一次跑就是这样，196 份全部丢失）。
/// 正确顺序：`body.chest`/`body.side` 这类**实际 hex 字段**优先，
/// 其次 `palette.base`，最后才试 `body.base`（且必须校验是 #RRGGBB）。
double? _baseLum(Map<String, dynamic> r) {
  String? hex;
  final body = r['body'];
  if (body is Map) {
    for (final k in ['chest', 'side', 'lower', 'base']) {
      final v = body[k];
      if (v is String && _isHex(v)) {
        hex = v;
        break;
      }
    }
  }
  if (hex == null && r['palette'] is Map) {
    final p = r['palette'] as Map;
    for (final k in ['base', 'dark', 'light']) {
      final v = p[k];
      if (v is String && _isHex(v)) {
        hex = v;
        break;
      }
    }
  }
  if (hex == null) return null;
  final h = hex.replaceFirst('#', '');
  final v = int.tryParse(h, radix: 16);
  if (v == null) return null;
  final rr = (v >> 16) & 0xFF, gg = (v >> 8) & 0xFF, bb = v & 0xFF;
  return (0.299 * rr + 0.587 * gg + 0.114 * bb) / 255.0;
}

bool _isHex(String s) =>
    RegExp(r'^#[0-9A-Fa-f]{6}$').hasMatch(s);
