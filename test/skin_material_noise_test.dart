/// 材质分级噪声的机制测试。
///
/// 这里只测 `applyNoise` 的取样几何与强度，不测具体 UV：材质分区是由
/// `_applyNoiseByMaterial` 按配方色归类的，归类结果已在整链路渲染里覆盖。
library;

import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/launcher/pixel_skin_painter.dart';

const int _n = 32;

PixelBuffer _solid(ui.Color c) {
  final b = PixelBuffer(_n);
  b.fill(0, 0, _n, _n, c);
  return b;
}

List<int> _snap(PixelBuffer b) => [
      for (var y = 0; y < _n; y++)
        for (var x = 0; x < _n; x++) b.get(x, y)!.toARGB32()
    ];

int _changed(PixelBuffer before, PixelBuffer after) {
  var n = 0;
  for (var y = 0; y < _n; y++) {
    for (var x = 0; x < _n; x++) {
      if (before.get(x, y) == null) continue;
      if (before.get(x, y)!.toARGB32() != after.get(x, y)!.toARGB32()) n++;
    }
  }
  return n;
}

/// 平均「横向同值连续长度」：金属刷痕是 3px 一段，布料织纹是 2px 一段。
double _meanRun(PixelBuffer b) {
  var runs = 0;
  var total = 0;
  for (var y = 0; y < _n; y++) {
    var len = 1;
    for (var x = 1; x < _n; x++) {
      if (b.get(x, y)!.toARGB32() == b.get(x - 1, y)!.toARGB32()) {
        len++;
      } else {
        total += len;
        runs++;
        len = 1;
      }
    }
    total += len;
    runs++;
  }
  return total / runs;
}

double _meanLumDelta(PixelBuffer before, PixelBuffer after) {
  var sum = 0.0;
  var n = 0;
  for (var y = 0; y < _n; y++) {
    for (var x = 0; x < _n; x++) {
      final a = before.get(x, y)!.toARGB32();
      final b2 = after.get(x, y)!.toARGB32();
      double lum(int v) =>
          (0.299 * ((v >> 16) & 0xFF) +
              0.587 * ((v >> 8) & 0xFF) +
              0.114 * (v & 0xFF)) /
          255;
      sum += (lum(a) - lum(b2)).abs();
      n++;
    }
  }
  return sum / n;
}

/// 平均「被抖像素」的明度位移：皮革单点幅度更大，但只有少数像素被抖，
/// 所以必须只看动过的那批像素，否则会被覆盖率稀释掉。
double _meanChangedDelta(PixelBuffer before, PixelBuffer after) {
  var sum = 0.0;
  var n = 0;
  double lum(int v) => (0.299 * ((v >> 16) & 0xFF) +
          0.587 * ((v >> 8) & 0xFF) +
          0.114 * (v & 0xFF)) /
      255;
  for (var y = 0; y < _n; y++) {
    for (var x = 0; x < _n; x++) {
      final a = before.get(x, y)!.toARGB32();
      final b2 = after.get(x, y)!.toARGB32();
      if (a == b2) continue;
      sum += (lum(a) - lum(b2)).abs();
      n++;
    }
  }
  return n == 0 ? 0 : sum / n;
}

void main() {
  const base = ui.Color(0xFF2E6B4F);

  // v1.10.20 起限色前的自由抖动默认关掉（tool 里的噪声只剩「锁盘颗粒」）。
  // 这些用例测的是 `applyNoise` 本身的取样几何与强度，所以显式打开覆盖率。
  setUp(() => setNoiseCoverage(0.6));
  tearDown(() => setNoiseCoverage(null));

  test('发光材质完全不抖（一个像素都不碰）', () {
    final before = _solid(base);
    final after = _solid(base);
    applyNoise(after, 0, 0, _n, _n, amount: 0.12, material: kNoiseEmissive);
    expect(_snap(after), equals(_snap(before)));
  });

  test('皮革比布料稀疏、幅度更大', () {
    final before = _solid(base);
    final cloth = _solid(base);
    final leather = _solid(base);
    applyNoise(cloth, 0, 0, _n, _n, amount: 0.10, material: kNoiseFabric);
    applyNoise(leather, 0, 0, _n, _n, amount: 0.10, material: kNoiseLeather);
    final c = _changed(before, cloth);
    final l = _changed(before, leather);
    expect(l, lessThan(c), reason: '皮革覆盖率更低，抖到的像素应少于布料');
    expect(l, greaterThan(0));
    expect(_meanChangedDelta(before, leather),
        greaterThan(_meanChangedDelta(before, cloth)),
        reason: '皮革单点幅度更大，被抖像素的平均位移应高于布料');
  });

  test('金属是横向刷痕（同值横段比布料长）', () {
    final cloth = _solid(base);
    final metal = _solid(base);
    applyNoise(cloth, 0, 0, _n, _n, amount: 0.10, material: kNoiseFabric);
    applyNoise(metal, 0, 0, _n, _n, amount: 0.10, material: kNoiseMetal);
    expect(_meanRun(metal), greaterThan(_meanRun(cloth)),
        reason: '3×1 块应比 2×2 块产生更长的横向同值段');
  });

  test('皮肤抖动幅度小于布料', () {
    final before = _solid(base);
    final cloth = _solid(base);
    final skin = _solid(base);
    applyNoise(cloth, 0, 0, _n, _n, amount: 0.10, material: kNoiseFabric);
    applyNoise(skin, 0, 0, _n, _n, amount: 0.10, material: kNoiseSkin);
    expect(_meanLumDelta(before, skin),
        lessThan(_meanLumDelta(before, cloth)));
  });

  test('每种材质都是确定性的', () {
    for (final m in const [
      kNoiseFabric,
      kNoiseLeather,
      kNoiseMetal,
      kNoiseSkin,
      kNoiseHair,
    ]) {
      final a = _solid(base);
      final b = _solid(base);
      applyNoise(a, 0, 0, _n, _n, amount: 0.09, salt: 7, material: m);
      applyNoise(b, 0, 0, _n, _n, amount: 0.09, salt: 7, material: m);
      expect(_snap(a), equals(_snap(b)), reason: '$m 必须可复现');
    }
  });

  test('only 谓词只抖指定区域', () {
    final before = _solid(base);
    final after = _solid(base);
    applyNoise(after, 0, 0, _n, _n,
        amount: 0.12,
        material: kNoiseLeather,
        only: (px, py) => px < 8);
    var touchedRight = 0;
    for (var y = 0; y < _n; y++) {
      for (var x = 8; x < _n; x++) {
        if (before.get(x, y)!.toARGB32() != after.get(x, y)!.toARGB32()) {
          touchedRight++;
        }
      }
    }
    expect(touchedRight, 0, reason: '谓词外区域不应被动过');
    expect(_changed(before, after), greaterThan(0));
  });

  test('半透明像素不被抖动（外层边角不脏）', () {
    final b = PixelBuffer(_n);
    b.fill(0, 0, _n, _n, const ui.Color(0x802E6B4F));
    final before = _snap(b);
    applyNoise(b, 0, 0, _n, _n, amount: 0.15, material: kNoiseLeather);
    expect(_snap(b), equals(before));
  });
}
