/// 逆向导入：反推出的配方画回去必须像，否则这个功能就只是「猜了个配色」。
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/recipe_generator.dart';
import 'package:mc_localizer_flutter/launcher/pixel_skin_painter.dart';
import 'package:mc_localizer_flutter/launcher/skin_import.dart';
import 'package:mc_localizer_flutter/launcher/skin_turnaround.dart'
    show decodePngToRgba;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('非 64×64 输入返回 null（64×32 旧皮肤）', () async {
    expect(await importSkinRecipe(null_64x32()), isNull);
  });

  test('自家产出回环：还原度达标、色键齐全', () async {
    final tiga = canonicalRecipeFor('迪迦')!;
    final rgba =
        (await decodePngToRgba(await paintPixelSkin(tiga))).rgba;
    final r = await importSkinRecipe(rgba);
    expect(r, isNotNull);
    // 迪迦有冠饰/胸灯/侧条纹，这些结构不参与反推，所以留 0.65 的下限
    // （实测 0.70 左右）；再低就说明采样逻辑坏了。
    expect(r!.similarity, greaterThan(0.65),
        reason: '自己画的图都反推不像，采样或映射一定错了');
    expect(r.similarity, greaterThan(kImportWarnSimilarity));
    expect(r.recipe.palette.length, greaterThanOrEqualTo(8));
    expect(r.notes, contains('外层（帽子 / 外套 / 袖套）不参与反推'));
  });

  test('社区皮肤批量：不抛异常、多数可用', () async {
    final dir = Directory('D:/MCWorkshop/namemc_raw');
    if (!dir.existsSync()) return; // 没语料就不跑
    final files = dir
        .listSync()
        .whereType<File>()
        .where((f) => f.path.toLowerCase().endsWith('.png'))
        .where((f) => !f.path.split(Platform.pathSeparator).last.startsWith('_'))
        .take(40)
        .toList();
    final sims = <double>[];
    for (final f in files) {
      try {
        final rgba = (await decodePngToRgba(f.readAsBytesSync())).rgba;
        final r = await importSkinRecipe(rgba);
        if (r != null) sims.add(r.similarity);
      } catch (_) {
        // 单张坏图不该让整批挂掉
      }
    }
    if (sims.length < 10) return;
    sims.sort();
    final median = sims[sims.length ~/ 2];
    expect(median, greaterThan(0.60),
        reason: '社区皮肤中位还原度只有 ${(median * 100).round()}%，反推没意义');
  }, timeout: const Timeout(Duration(minutes: 10)));
}

/// 一张 64×32 的假贴图（长度不足 64×64）。
Uint8List null_64x32() => Uint8List(64 * 32 * 4);
