/// 批量「从扩写开始」重生成内置皮肤配方。
///
/// 链路与 App 内一键生成完全一致：
///   短提示词 → PromptExpander（AI 扩写）→ generateRecipeFromEngine（AI 出配方）
///   → 本地 paintPixelSkin 渲染。
///
/// 用法（Key 只从环境变量进，不落盘）：
///   AB_KEY=... AB_BASE=https://api.siliconflow.cn/v1 \
///   AB_MODEL=deepseek-ai/DeepSeek-V4.1-Flash \
///   AB_JOBS_FILE=build/regen_jobs_sample.json \
///   AB_OUT=build/regen/sample.json \
///   flutter test tools/regen_builtin_recipes.dart
///
/// 可选环境变量：
///   AB_CONCURRENCY=3   并发条数（默认 3）
///   AB_DUMP=1          额外输出 8× 放大 PNG 到 build/regen/preview/（看效果用）
///   AB_LIMIT=10        只跑前 N 条
///
/// 为什么要 flutter test 而不是 dart run：paintPixelSkin 用 dart:ui 编码 PNG，
/// 纯 Dart VM 没有这个库。代价是 flutter_test 默认拦真实网络，所以下面先置空
/// HttpOverrides（与 tools/skin_gen_e2e.dart 同款处理）。
library;

import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/engines.dart';
import 'package:mc_localizer_flutter/core/prompt_expander.dart';
import 'package:mc_localizer_flutter/core/recipe_generator.dart';
import 'package:mc_localizer_flutter/core/skin_recipe.dart';
import 'package:mc_localizer_flutter/launcher/pixel_skin_painter.dart';

Future<void> _dumpFlat(SkinRecipe r, String path) async {
  final png = await paintPixelSkin(r);
  final codec = await ui.instantiateImageCodec(png);
  final img = (await codec.getNextFrame()).image;
  const z = 8;
  final rec = ui.PictureRecorder();
  final c = ui.Canvas(rec);
  c.scale(z.toDouble());
  c.drawImage(img, ui.Offset.zero, ui.Paint()..filterQuality = ui.FilterQuality.none);
  final pic = rec.endRecording();
  final out = await pic.toImage(img.width * z, img.height * z);
  final data = await out.toByteData(format: ui.ImageByteFormat.png);
  File(path).writeAsBytesSync(data!.buffer.asUint8List());
}

void main() {
  test('批量重生成内置皮肤配方', () async {
    HttpOverrides.global = null;

    final key = Platform.environment['AB_KEY'] ?? '';
    final base = Platform.environment['AB_BASE'] ?? '';
    final model = Platform.environment['AB_MODEL'] ?? '';
    final jobsFile = Platform.environment['AB_JOBS_FILE'] ?? '';
    final outFile = Platform.environment['AB_OUT'] ?? 'build/regen/out.json';
    final concurrency =
        int.tryParse(Platform.environment['AB_CONCURRENCY'] ?? '') ?? 3;
    final dump = Platform.environment['AB_DUMP'] == '1';
    final limit = int.tryParse(Platform.environment['AB_LIMIT'] ?? '') ?? 0;

    if (key.isEmpty || base.isEmpty || model.isEmpty || jobsFile.isEmpty) {
      fail('缺少 AB_KEY / AB_BASE / AB_MODEL / AB_JOBS_FILE 环境变量');
    }

    final jobs = (jsonDecode(File(jobsFile).readAsStringSync()) as List)
        .cast<Map<String, dynamic>>();
    final targets = limit > 0 ? jobs.take(limit).toList() : jobs;

    // 续跑：读已有输出，跳过已成功的条目（中断后重跑不用从头来）
    final done = <String, Map<String, dynamic>>{};
    final out = File(outFile);
    if (out.existsSync()) {
      try {
        for (final e in (jsonDecode(out.readAsStringSync()) as List)) {
          final m = e as Map<String, dynamic>;
          if (m['ok'] == true) done[m['file'] as String] = m;
        }
      } catch (_) {}
    }

    final engine = EngineConfig()
      ..apiKey = key
      ..baseUrl = base
      ..model = model
      ..temperature = 0.7;

    final previewDir = Directory('build/regen/preview');
    if (dump) previewDir.createSync(recursive: true);

    final results = <Map<String, dynamic>>[];
    final log = StringBuffer();
    var index = 0;

    Future<void> runOne(Map<String, dynamic> job) async {
      final file = job['file'] as String;
      final name = job['name'] as String;
      final slim = (job['model'] as String? ?? 'classic') == 'slim';
      final prompt = job['prompt'] as String;
      if (done.containsKey(file)) {
        results.add(done[file]!);
        log.writeln('[跳过] $file（已成功）');
        return;
      }
      final sw = Stopwatch()..start();
      try {
        String source = prompt;
        try {
          source = await PromptExpander(timeout: const Duration(seconds: 180))
              .expand(
            PromptExpandConfig(apiKey: key, baseUrl: base, model: model),
            prompt,
            slim: slim,
          );
        } catch (e) {
          log.writeln('[扩写失败] $file: $e → 用原提示词继续');
        }

        final recipe = await generateRecipeFromEngine(
          engine,
          source,
          modelOverride: model,
          slim: slim,
          timeout: const Duration(minutes: 4),
        );

        final entry = <String, dynamic>{
          'file': file,
          'name': name,
          'model': job['model'],
          'category': job['category'],
          'recipe': recipe.toJson(),
          'expanded': source,
          'ok': true,
          'ms': sw.elapsedMilliseconds,
        };
        results.add(entry);
        log.writeln('[成功] $file  ${sw.elapsedMilliseconds}ms');

        if (dump) {
          final png = await paintPixelSkin(recipe);
          File('${previewDir.path}/${file.replaceAll('.png', '')}'
                  '_new.png')
              .writeAsBytesSync(png);
          await _dumpFlat(recipe, '${previewDir.path}/'
              '${file.replaceAll('.png', '')}_new_x8.png');
        }
      } catch (e) {
        results.add(<String, dynamic>{
          'file': file,
          'name': name,
          'model': job['model'],
          'category': job['category'],
          'ok': false,
          'error': '$e',
        });
        log.writeln('[失败] $file: $e');
      }
    }

    // 简单并发池：每批 concurrency 个，确保进度及时落盘
    while (index < targets.length) {
      final batch = targets.skip(index).take(concurrency).toList();
      index += batch.length;
      await Future.wait(batch.map(runOne));
      // 每批落盘一次，中断也不会丢
      Directory(File(outFile).parent.path).createSync(recursive: true);
      File(outFile).writeAsStringSync(
          const JsonEncoder.withIndent(' ').convert(results));
      log.writeln('--- 进度 ${results.where((r) => r['ok'] == true).length}'
          '/${targets.length}');
    }

    File('$outFile.report.txt').writeAsStringSync(log.toString());
    final okCount = results.where((r) => r['ok'] == true).length;
    // ignore: avoid_print
    print('完成 $okCount / ${targets.length}');
    // ignore: avoid_print
    print(log.toString());
  }, timeout: const Timeout(Duration(minutes: 240)));
}
