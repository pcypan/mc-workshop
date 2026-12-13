/// 把「从扩写开始」重生成的结果渲染成 PNG，覆盖 assets/builtin_skins/。
///
/// 用法（项目根目录）：
///   AB_REGEN=build/regen/all.json flutter test tools/apply_regen_to_assets.dart
///
/// 只处理 ok=true 的条目；写盘前会先备份旧 PNG 到 build/regen/old_png/。
/// 渲染走 paintPixelSkin（与 App 内保存候选完全同一条链路），不经过任何
/// 手写像素逻辑，保证 assets 里的图与配方一一对应。
///
/// 关键：先过 normalizeRenderFields 再渲染。生产链路（generateRecipeFromEngine）
/// 内部就是「出配方 → normalize → 返回」，这里必须完全一致；否则会用归一化前的
/// 配方渲染（典型症状：衣服色引用调色板里不存在的 `cloth`，整身变灰）。
/// AB_WRITEBACK=1 时把归一化后的配方写回 AB_REGEN，供配方库同步使用。
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/recipe_generator.dart';
import 'package:mc_localizer_flutter/core/skin_recipe.dart';
import 'package:mc_localizer_flutter/launcher/pixel_skin_painter.dart';

void main() {
  test('渲染重生成结果覆盖内置皮肤', () async {
    final regenPath = Platform.environment['AB_REGEN'] ?? 'build/regen/all.json';
    final only = Platform.environment['AB_ONLY'] ?? ''; // 逗号分隔文件名
    final writeBack = Platform.environment['AB_WRITEBACK'] == '1';
    final all = (jsonDecode(File(regenPath).readAsStringSync()) as List)
        .cast<Map<String, dynamic>>();

    // AB_OUTDIR 让同一批配方渲染到别处（A/B 对比用，不碰 assets）
    final dir = Directory(
        Platform.environment['AB_OUTDIR'] ?? 'assets/builtin_skins');
    if (Platform.environment['AB_OUTDIR'] != null) {
      dir.createSync(recursive: true);
    }
    final oldDir = Directory('build/regen/old_png')
      ..createSync(recursive: true);

    var n = 0;
    for (final e in all) {
      if (e['ok'] != true) continue;
      final file = e['file'] as String;
      if (only.isNotEmpty &&
          !only.split(',').map((s) => s.trim()).contains(file)) {
        continue;
      }
      final dst = File('${dir.path}/$file');
      final recipe = normalizeRenderFields(
          SkinRecipe.fromJson((e['recipe'] as Map).cast<String, dynamic>()));
      // 只备份一次：重复渲染时不要用中间产物覆盖真正的原始图。
      final bak = File('${oldDir.path}/$file');
      if (dst.existsSync() && !bak.existsSync()) {
        dst.copySync(bak.path);
      }
      final png = await paintPixelSkin(recipe);
      dst.writeAsBytesSync(png);
      e['recipe'] = recipe.toJson();
      n++;
      // ignore: avoid_print
      print('$file  ${png.length} bytes  ${recipe.name}  '
          'body=${recipe.body.base} arms=${recipe.arms.base}');
    }

    if (writeBack) {
      File(regenPath).writeAsStringSync(
          const JsonEncoder.withIndent(' ').convert(all));
    }
    // ignore: avoid_print
    print('覆盖 $n 张 -> ${dir.path}${writeBack ? '（配方已归一化回写）' : ''}');
    expect(n, greaterThan(0));
  }, timeout: const Timeout(Duration(minutes: 30)));
}
