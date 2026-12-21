// 噪声 A/B 的量化对比：只看「颗粒有没有把颜色洗掉」。
//
// 同一张配方色 + 两种噪声策略。取每个被改到的像素 5×5 邻域里的众数色当作
// 「该处原色」，再分别量 old / new 相对原色的彩度损失与色相偏移：
//   彩度损失 —— 原色 chroma 减当前 chroma（越大越「发灰」）
//   色相偏移 —— 与原色色相差（度，越大越「变色」）
//
// 用法：flutter test tools/noise_ab_stats.dart
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';

const _files = <String>[
  'bubblegum-brawler.png',
  'dragonball-warrior.png',
  'solaris-radiance.png',
  'petal-medic.png',
];

void main() {
  test('噪声 A/B 量化', () async {
    // ignore: avoid_print
    print('== 相对「无噪声基准」逐像素差 ==');
    for (final f in _files) {
      final b = File('build/noise_ab/base/$f');
      final o = File('build/noise_ab/old/$f');
      final n = File('build/noise_ab/new/$f');
      if (!b.existsSync() || !o.existsSync() || !n.existsSync()) continue;
      final bb = b.readAsBytesSync();
      final dOld = await _diff(bb, o.readAsBytesSync());
      final dNew = await _diff(bb, n.readAsBytesSync());
      // ignore: avoid_print
      print('$f | 抖动覆盖 ${(dOld.touched * 100).toStringAsFixed(1)}% | '
          '彩度损失 old ${dOld.chromaLoss.toStringAsFixed(1)} → '
          'new ${dNew.chromaLoss.toStringAsFixed(1)} | '
          '色相偏移 old ${dOld.hueDrift.toStringAsFixed(1)}° → '
          'new ${dNew.hueDrift.toStringAsFixed(1)}° | '
          '明度变化 old ${dOld.valueDelta.toStringAsFixed(1)} → '
          'new ${dNew.valueDelta.toStringAsFixed(1)}');
      final k = await _brightSide(bb, o.readAsBytesSync(), n.readAsBytesSync());
      if (k != null) {
        // ignore: avoid_print
        print('    提亮侧彩度保留率 old ${(k.$1 * 100).toStringAsFixed(1)}% | '
            'new ${(k.$2 * 100).toStringAsFixed(1)}%');
      }
    }
  }, timeout: const Timeout(Duration(minutes: 5)));
}

/// 只看「噪声把像素提亮」的那一半：量彩度相对基准保留了多少。
/// 返回 (old 保留率, new 保留率)。白混会掉饱和（<1），同色相缩放应接近 1。
Future<(double, double)?> _brightSide(
    Uint8List base, Uint8List oldPng, Uint8List newPng) async {
  Future<Uint8List> raw(Uint8List p) async {
    final im = (await (await ui.instantiateImageCodec(p)).getNextFrame()).image;
    final d = (await im.toByteData(format: ui.ImageByteFormat.rawRgba))!
        .buffer
        .asUint8List();
    im.dispose();
    return d;
  }

  final b = await raw(base), o = await raw(oldPng), n = await raw(newPng);
  var oldRatio = 0.0, newRatio = 0.0, cnt = 0;
  for (var i = 0; i < b.length; i += 4) {
    if (b[i + 3] < 200) continue;
    final bv = b[i] + b[i + 1] + b[i + 2];
    final ov = o[i] + o[i + 1] + o[i + 2];
    final nv = n[i] + n[i + 1] + n[i + 2];
    if (nv - bv < 9) continue; // 只要新版本明显提亮的那批（等效被正向抖动）
    final cb = _chroma(b[i], b[i + 1], b[i + 2]);
    if (cb < 12) continue; // 近灰色没法比彩度
    oldRatio += _chroma(o[i], o[i + 1], o[i + 2]) / cb;
    newRatio += _chroma(n[i], n[i + 1], n[i + 2]) / cb;
    cnt++;
  }
  if (cnt < 20) return null;
  return (oldRatio / cnt, newRatio / cnt);
}

class _D {
  double touched = 0;
  double chromaLoss = 0;
  double hueDrift = 0;
  double valueDelta = 0;
}

double _chroma(int r, int g, int b) {
  final mx = [r, g, b].reduce((p, q) => p > q ? p : q);
  final mn = [r, g, b].reduce((p, q) => p < q ? p : q);
  return (mx - mn).toDouble();
}

double _hue(int r, int g, int b) {
  final mx = [r, g, b].reduce((a, b) => a > b ? a : b).toDouble();
  final mn = [r, g, b].reduce((a, b) => a < b ? a : b).toDouble();
  if (mx == mn) return -1;
  final d = mx - mn;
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

/// [base] 是无噪声版本，[after] 是加了噪声的版本。
Future<_D> _diff(Uint8List base, Uint8List after) async {
  final i1 = (await (await ui.instantiateImageCodec(base)).getNextFrame()).image;
  final i2 = (await (await ui.instantiateImageCodec(after)).getNextFrame()).image;
  final w = i1.width, h = i1.height;
  final d1 = (await i1.toByteData(format: ui.ImageByteFormat.rawRgba))!
      .buffer
      .asUint8List();
  final d2 = (await i2.toByteData(format: ui.ImageByteFormat.rawRgba))!
      .buffer
      .asUint8List();
  i1.dispose();
  i2.dispose();

  int px(Uint8List d, int x, int y, int c) => d[(y * w + x) * 4 + c];

  var touched = 0, total = 0;
  var loss = 0.0, hue = 0.0, val = 0.0;

  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      if (px(d1, x, y, 3) < 200) continue;
      total++;
      final br = px(d1, x, y, 0), bg = px(d1, x, y, 1), bb = px(d1, x, y, 2);
      final ar = px(d2, x, y, 0), ag = px(d2, x, y, 1), ab = px(d2, x, y, 2);
      if (br == ar && bg == ag && bb == ab) continue;
      touched++;

      final cb = _chroma(br, bg, bb), ca = _chroma(ar, ag, ab);
      loss += (cb - ca) > 0 ? (cb - ca) : 0;
      val += (((ar + ag + ab) - (br + bg + bb)) / 3).abs();

      final hb = _hue(br, bg, bb), ha = _hue(ar, ag, ab);
      if (hb >= 0 && ha >= 0) {
        var dh = (ha - hb).abs();
        if (dh > 180) dh = 360 - dh;
        hue += dh;
      }
    }
  }
  final k = touched == 0 ? 1 : touched;
  return _D()
    ..touched = total == 0 ? 0 : touched / total
    ..chromaLoss = loss / k
    ..hueDrift = hue / k
    ..valueDelta = val / k;
}
