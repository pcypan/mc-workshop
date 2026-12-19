/// 色阶色相偏移 + 左右方向光的守卫。
///
/// 守四件事：
/// 1. 阴影色阶真的往冷端偏、高光往暖端偏（不是只喊口号）；
/// 2. 偏移**不动明度**——审查阈值建立在明度跨度上，动了就全错位；
/// 3. 无彩色（灰、近白）不被偏移污染；
/// 4. 贴图层面左右两侧确实一侧亮一侧暗（光源有方向，不是环境光均匀糊亮）。
library;

import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/skin_recipe.dart';
import 'package:mc_localizer_flutter/launcher/pixel_skin_painter.dart';
import 'package:mc_localizer_flutter/launcher/skin_turnaround.dart';

Map<String, dynamic> rampRecipe() => {
      'name': 'Hue Ranger',
      'shading': 'ramp',
      'palette': {
        'skin': '#E8BD93',
        'skinShade': '#C79A72',
        'base': '#2E6B4F',
        'dark': '#1F4A36',
        'light': '#3F8663',
        'accent': '#D9A441',
        'accent2': '#8C3B2E',
        'eye': '#1A2A22',
        'glow': '#F2E2B8',
        'trim': '#14211B',
        'hair': '#4A3325',
      },
      'head': {
        'base': 'skin',
        'hairStyle': 'bob',
        'hairHex': 'hair',
        'brow': 'hair',
        'mouth': 'trim',
        'eye': 'eye',
        'jaw': 'skinShade',
      },
      'body': {
        'base': 'base',
        'chest': 'light',
        'side': 'dark',
        'inner': 'dark',
        'emblem': 'accent',
        'lower': 'dark',
      },
      'arms': {
        'base': 'base',
        'shoulder': 'accent',
        'side': 'dark',
        'wrist': 'accent2',
        'lower': 'dark',
      },
      'legs': {
        'base': 'dark',
        'center': 'trim',
        'side': 'dark',
        'boot': 'trim',
        'belt': 'accent2',
      },
      'outer': {'hat': 'none', 'jacket': 'base', 'cuffs': 'accent2'},
    };

/// 测试用的最小 HSL 转换（只算色相，够判定方向）。
double hueOf(ui.Color c) {
  final r = c.r, g = c.g, b = c.b;
  final mx = [r, g, b].reduce((a, b) => a > b ? a : b);
  final mn = [r, g, b].reduce((a, b) => a < b ? a : b);
  final d = mx - mn;
  if (d == 0) return -1; // 无彩色
  double h;
  if (mx == r) {
    h = ((g - b) / d) % 6;
  } else if (mx == g) {
    h = (b - r) / d + 2;
  } else {
    h = (r - g) / d + 4;
  }
  h *= 60;
  return h < 0 ? h + 360 : h;
}

double hueGap(double a, double b) {
  final d = (a - b).abs() % 360;
  return d > 180 ? 360 - d : d;
}

double lumOf(ui.Color c) => 0.2126 * c.r + 0.7152 * c.g + 0.0722 * c.b;

/// 取某面（UV 左上角 + 宽高）的平均亮度。
double meanLum(Uint8List rgba, int w, int x0, int y0, int fw, int fh) {
  var sum = 0.0;
  var n = 0;
  for (var y = y0; y < y0 + fh; y++) {
    for (var x = x0; x < x0 + fw; x++) {
      final i = (y * w + x) * 4;
      if (rgba[i + 3] < 250) continue; // 跳过镂空/透明像素
      sum += 0.2126 * rgba[i] + 0.7152 * rgba[i + 1] + 0.0722 * rgba[i + 2];
      n++;
    }
  }
  return n == 0 ? double.nan : sum / n;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('色相偏移', () {
    test('阴影推向冷端、高光推向暖端', () {
      final base = const ui.Color(0xFFD94A2B); // 橙红，手绘皮肤的常见暖色
      final ramp = ShadeRamp(base);

      final hBase = hueOf(base);
      final hDark = hueOf(ramp.darkest);
      final hLight = hueOf(ramp.brightest);

      // 冷端锚点 250°（蓝紫）、暖端锚点 55°（暖黄）
      expect(hueGap(hDark, 250), lessThan(hueGap(hBase, 250)),
          reason: '最暗阶应比主色更接近冷端：base=$hBase dark=$hDark');
      expect(hueGap(hLight, 55), lessThan(hueGap(hBase, 55)),
          reason: '最亮阶应比主色更接近暖端：base=$hBase light=$hLight');
    });

    test('明度不受色相偏移影响（与原派生算法逐阶一致）', () {
      final base = const ui.Color(0xFF2E6B4F); // 饱和绿
      final ramp = ShadeRamp(base);
      // 原算法：暗端 darken(lv)、亮端 lighten((lv-1))
      const levels = [0.40, 0.52, 0.66, 0.82, 1.00, 1.14, 1.28, 1.43, 1.58];
      for (var i = 0; i < levels.length; i++) {
        final lv = levels[i];
        final ref = lv <= 1.0
            ? PixelBuffer.darken(base, lv)
            : PixelBuffer.lighten(base, lv - 1.0);
        expect((lumOf(ramp.step(i)) - lumOf(ref)).abs(), lessThan(0.02),
            reason: '第 $i 阶明度被偏移改动了');
      }
    });

    test('无彩色不被染上色相', () {
      for (final c in [
        const ui.Color(0xFF808080),
        const ui.Color(0xFFF2F2F2),
        const ui.Color(0xFF141414),
        const ui.Color(0xFFFFFFFF),
      ]) {
        final ramp = ShadeRamp(c);
        for (var i = 0; i < ramp.length; i++) {
          final s = ramp.step(i);
          // 三通道最大差极小即视为无彩
          final mx = [s.r, s.g, s.b].reduce((a, b) => a > b ? a : b);
          final mn = [s.r, s.g, s.b].reduce((a, b) => a < b ? a : b);
          expect(mx - mn, lessThan(0.02),
              reason: '无彩色 ${c.toARGB32().toRadixString(16)} 第 $i 阶被染色');
        }
      }
    });

    test('色阶明度单调递增（偏移不破坏排序）', () {
      final ramp = ShadeRamp(const ui.Color(0xFF8C3B2E));
      for (var i = 1; i < ramp.length; i++) {
        expect(lumOf(ramp.step(i)), greaterThanOrEqualTo(lumOf(ramp.step(i - 1))),
            reason: '第 $i 阶比前一阶更暗');
      }
    });
  });

  group('方向光', () {
    test('系数排序：顶 > 正 > 背 > 受光侧 > 背光侧 > 底', () {
      expect(FaceLight.top, greaterThan(FaceLight.front));
      expect(FaceLight.front, greaterThan(FaceLight.back));
      expect(FaceLight.back, greaterThan(FaceLight.left));
      expect(FaceLight.left, greaterThan(FaceLight.right));
      expect(FaceLight.right, greaterThan(FaceLight.bottom));
      // 左右差要够跨档，否则看不出方向
      expect(FaceLight.left - FaceLight.right, greaterThan(0.10));
    });

    test('贴图里左右两侧一亮一暗（头 / 躯干 / 右臂）', () async {
      // 头部用无发型配方测：有发型时侧面被头发整块盖住，测的是头发不是侧脸。
      // 外套也关掉：袖子会整块盖在手臂侧面上，测出来的是袖子不是手臂。
      final j = rampRecipe();
      (j['head'] as Map)['hairStyle'] = 'none';
      j['outer'] = {'hat': 'none', 'jacket': 'none', 'cuffs': 'none'};
      final png = await paintPixelSkin(SkinRecipe.fromJson(j));
      final img = await decodePngToRgba(png);

      // 只取侧脸上半部分：下半被下颌（jaw）接管，两侧同色
      final headRight = meanLum(img.rgba, img.width, 0, 8, 8, 4); // 角色右侧
      final headLeft = meanLum(img.rgba, img.width, 16, 8, 8, 4); // 角色左侧
      expect(headRight, greaterThan(headLeft + 2),
          reason: '头部左右侧亮度差不足：右=$headRight 左=$headLeft');

      final bodyRight = meanLum(img.rgba, img.width, 16, 20, 4, 5);
      final bodyLeft = meanLum(img.rgba, img.width, 28, 20, 4, 5);
      expect(bodyRight, greaterThan(bodyLeft + 8),
          reason: '躯干左右侧亮度差不足：右=$bodyRight 左=$bodyLeft');

      // 只取肩章那三行的第 2~3 列：第 0 列是「袖侧条」（恒定压暗一阶，
      // 且只有一侧有），混进来会把光照差整个掩掉；下半段用 lower 材质，
      // 明度本身压得更低，混在一起也会互相抵消。
      final armOuter = meanLum(img.rgba, img.width, 42, 20, 2, 3);
      final armInner = meanLum(img.rgba, img.width, 50, 20, 2, 3);
      expect(armOuter, greaterThan(armInner + 15),
          reason: '右臂内外侧亮度差不足：外侧=$armOuter 内侧=$armInner');
    });
  });
}
