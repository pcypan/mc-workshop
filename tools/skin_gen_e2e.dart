// 端到端跑一遍真实皮肤生成链路：短提示 → 模型扩写 → 模型出 JSON 配方 → 本地渲染。
//
// 用法（Key 只从环境变量进，不落盘）：
//   AB_KEY=... AB_BASE=https://api.siliconflow.cn/v1 \
//   AB_MODEL=deepseek-ai/DeepSeek-V4.1-Flash \
//   AB_JOBS='名字|0|提示词;;名字|1|提示词' \
//   flutter test tools/skin_gen_e2e.dart
//
// 输出：build/e2e/recipes.json（可直接喂给 skin_3d_preview.dart）
//       build/e2e/e2e_report.txt（每一步的耗时与失败原因）
//
// 为什么用 flutter test 而不是 dart run：paintPixelSkin 要用 dart:ui 编码 PNG，
// 纯 Dart VM 没有这个库。代价是 flutter_test 默认会拦掉真实网络（HttpOverrides
// 返回 400），所以下面第一步就是把 HttpOverrides 置空。
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/engines.dart';
import 'package:mc_localizer_flutter/core/prompt_expander.dart';
import 'package:mc_localizer_flutter/core/recipe_generator.dart';
import 'package:mc_localizer_flutter/core/skin_recipe.dart';
import 'package:mc_localizer_flutter/launcher/pixel_skin_painter.dart';

const String _outDir = 'build/e2e';

Future<Uint8List> _png(ui.Image img) async {
  final d = await img.toByteData(format: ui.ImageByteFormat.png);
  return d!.buffer.asUint8List();
}

/// 渲染 64×64 平面皮肤并放大 8×，方便直接看像素。
Future<void> _dumpFlat(SkinRecipe r, String path) async {
  final png = await paintPixelSkin(r);
  final codec = await ui.instantiateImageCodec(png);
  final img = (await codec.getNextFrame()).image;
  const z = 8;
  final rec = ui.PictureRecorder();
  final c = ui.Canvas(rec, const ui.Rect.fromLTWH(0, 0, 512, 512));
  c.drawImageRect(
    img,
    const ui.Rect.fromLTWH(0, 0, 64, 64),
    const ui.Rect.fromLTWH(0, 0, 512, 512),
    ui.Paint()..filterQuality = ui.FilterQuality.none,
  );
  final out = await _png(await rec.endRecording().toImage(512, 512));
  File(path).writeAsBytesSync(out);
  img.dispose();
  // ignore: unused_local_variable
  final _ = z;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('真实生成链路', () async {
    // flutter_test 会把 HttpClient 换成返回 400 的假实现，必须解掉才能联网。
    HttpOverrides.global = null;

    final key = Platform.environment['AB_KEY'] ?? '';
    final base = Platform.environment['AB_BASE'] ?? '';
    final model = Platform.environment['AB_MODEL'] ?? '';
    final jobsRaw = Platform.environment['AB_JOBS'] ?? '';
    if (key.isEmpty || base.isEmpty || model.isEmpty || jobsRaw.isEmpty) {
      fail('缺少 AB_KEY / AB_BASE / AB_MODEL / AB_JOBS 环境变量');
    }

    final engine = EngineConfig()
      ..apiKey = key
      ..baseUrl = base
      ..model = model
      ..temperature = 0.7;

    Directory(_outDir).createSync(recursive: true);
    final log = StringBuffer();
    final out = <Map<String, dynamic>>[];

    for (final job in jobsRaw.split(';;')) {
      final parts = job.split('|');
      if (parts.length < 3) continue;
      final name = parts[0].trim();
      final slim = parts[1].trim() == '1';
      final prompt = parts[2].trim();

      log.writeln('=' * 60);
      log.writeln('角色: $name  slim=$slim  输入: $prompt');

      // 1) 扩写：短输入信息量太少，直接出配方会套默认英雄配色。
      var source = prompt;
      final sw = Stopwatch()..start();
      try {
        final expanded = await PromptExpander(
          timeout: const Duration(seconds: 180),
        ).expand(
          PromptExpandConfig(apiKey: key, baseUrl: base, model: model),
          prompt,
          slim: slim,
        );
        source = expanded;
        log.writeln('[扩写] ${sw.elapsedMilliseconds}ms');
        log.writeln(source);
      } catch (e) {
        log.writeln('[扩写失败] $e  → 用原输入继续');
      }

      // 2) 出配方
      final sw2 = Stopwatch()..start();
      try {
        final recipe = await generateRecipeFromEngine(
          engine,
          source,
          modelOverride: model,
          slim: slim,
          timeout: const Duration(minutes: 4),
        );
        final sw3 = Stopwatch()..start();
        final file = '${_outDir}_$name.png';
        await _dumpFlat(recipe, file);
        log.writeln('[配方] ${sw2.elapsedMilliseconds}ms  [渲染] '
            '${sw3.elapsedMilliseconds}ms');

        final j = recipe.toJson();
        log.writeln('[外层] ${jsonEncode(j['outer'])}');
        out.add({
          'file': '$name.png',
          'name': name,
          'model': slim ? 'slim' : 'classic',
          'category': 'e2e',
          'recipe': j,
          'expanded': source,
        });
      } on RecipeGenException catch (e) {
        log.writeln('[配方失败] ${e.message}');
      } catch (e) {
        log.writeln('[异常] $e');
      }
    }

    File('$_outDir/recipes.json')
        .writeAsStringSync(jsonEncode(out), encoding: utf8);
    File('$_outDir/e2e_report.txt').writeAsStringSync(log.toString());
    // ignore: avoid_print
    print('成功 ${out.length} / 目标 ${jobsRaw.split(";;").length}');
    // ignore: avoid_print
    print(log.toString());
  }, timeout: const Timeout(Duration(minutes: 8)));
}
