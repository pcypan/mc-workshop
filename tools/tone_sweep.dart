// 明暗配额（toneK）扫描：同一份配方，只改 toneK，看品牌色被洗成什么样。
//
// 用法：flutter test tools\tone_sweep.dart
//   SRC=build\dual\A\iron_man.json  OUTDIR=build\tone  KS=0.33,0.5,0.75,1.0
// 产物：OUTDIR\k<值>\<名字>.png
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/skin_recipe.dart';
import 'package:mc_localizer_flutter/launcher/pixel_skin_painter.dart';

/// 复制一份配方并把 toneK 换成 [k]。
///
/// 用 `toJson()` 存下来的配方**读回来 toneK 恒为 1.0**（toJson 不写这个字段），
/// 所以这里必须手工重建：先 fromJson 再逐字段搬运，只覆盖 toneK。
SkinRecipe _withTone(SkinRecipe r, double k) => SkinRecipe(
      name: r.name,
      palette: r.palette,
      head: r.head,
      body: r.body,
      arms: r.arms,
      legs: r.legs,
      outer: r.outer,
      cape: r.cape,
      shading: r.shading,
      noise: r.noise,
      colorLimit: r.colorLimit,
      toneK: k,
      highlightBoost: r.highlightBoost,
    );

void main() {
  test('toneK 扫描', () async {
    final src = Platform.environment['SRC'] ?? 'build/dual/A/iron_man.json';
    final outDir = Platform.environment['OUTDIR'] ?? 'build/tone';
    final ks = (Platform.environment['KS'] ?? '0.33,0.5,0.75,1.0')
        .split(',')
        .map((e) => double.tryParse(e.trim()))
        .whereType<double>()
        .toList();
    expect(ks, isNotEmpty, reason: 'KS 不能为空');

    final json = jsonDecode(File(src).readAsStringSync()) as Map<String, dynamic>;
    final base = SkinRecipe.fromJson(json);
    final name = File(src).uri.pathSegments.last.replaceAll('.json', '.png');
    // fromJson 拿到的 toneK 已是 1.0，这里扫的是「整图统一乘数」的效果。
    for (final k in ks) {
      final dir = Directory('$outDir/k$k')..createSync(recursive: true);
      final png = await paintPixelSkin(_withTone(base, k), lockTone: true);
      File('${dir.path}/$name').writeAsBytesSync(png);
      // ignore: avoid_print
      print('k=$k -> ${dir.path}/$name');
    }
  }, timeout: const Timeout(Duration(minutes: 5)));
}
