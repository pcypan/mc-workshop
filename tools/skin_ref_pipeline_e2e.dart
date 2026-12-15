// 参考图链路实跑（与皮肤生成器页面走同一套函数，逐字对齐）：
//
//   参考图 → analyzeSkinReference（视觉模型 + 本地采样）
//          → toRecipePromptClause（描述 + 分区色）
//          → generateSkinBatch(allowPreset: false)（配方模型，禁止 canonical）
//          → paintPixelSkin(lockTone: true)（本机按 UV 逐像素绘制）
//
// 为什么单独写一条而不是改 tools/vl_ref_e2e.dart：那条是"外部先算好描述、
// 只测配方与绘制"，这条要的是把页面新增的三处行为（跳过 canonical、跳过
// 扩写、关明暗配额）一起纳入回归，任何一处接线错了都会在这里暴露。
//
// 用法：
//   $env:REF='build\probe_cos2.jpg'
//   $env:NAME='ultraman'
//   $env:AB_KEY=...            # 翻译接口 Key
//   $env:VIS_MODEL='Qwen/Qwen3-VL-32B-Instruct'（可选）
//   $env:NAME_HINT='奥特曼'     # 可选，用户会写在提示词框里的名字
//   flutter test tools\skin_ref_pipeline_e2e.dart
//
// 输出：build\skin_ref\<name>.png / .json / .txt（含耗时与分区色）
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/engines.dart';
import 'package:mc_localizer_flutter/core/skin_batch.dart';
import 'package:mc_localizer_flutter/core/skin_reference.dart';
import 'package:mc_localizer_flutter/core/vision_chat.dart';
import 'package:mc_localizer_flutter/launcher/pixel_skin_painter.dart';

const String _out = 'build/skin_ref';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('参考图 → 视觉模型 → 配方 → 64×64（页面同款路径）', () async {
    HttpOverrides.global = null;
    final refPath = Platform.environment['REF'] ?? '';
    final name = Platform.environment['NAME'] ?? 'ref';
    final key = Platform.environment['AB_KEY'] ?? '';
    final base = Platform.environment['AB_BASE'] ?? 'https://api.siliconflow.cn/v1';
    final recipeModel =
        Platform.environment['AB_MODEL'] ?? 'deepseek-ai/DeepSeek-V4.1-Flash';
    final visModel =
        Platform.environment['VIS_MODEL'] ?? 'Qwen/Qwen3-VL-32B-Instruct';
    final hint = Platform.environment['NAME_HINT'] ?? '';
    if (key.isEmpty) fail('缺少 AB_KEY');
    if (refPath.isEmpty) fail('缺少 REF');

    Directory(_out).createSync(recursive: true);
    final log = StringBuffer();

    // 1) 看懂图（视觉模型 + 本地采样兜底）
    final sw1 = Stopwatch()..start();
    final analysis = await analyzeSkinReference(
      VisionChatConfig(baseUrl: base, apiKey: key, model: visModel),
      imageBytes: File(refPath).readAsBytesSync(),
      hintText: hint,
    );
    log.writeln('视觉模型 ${sw1.elapsedMilliseconds}ms · $analysis');
    log.writeln('subject=${analysis.subject} frame=${analysis.frameHint} '
        'gender=${analysis.genderHint} partial=${analysis.isPartialFrame}');
    log.writeln('colors=${jsonEncode(analysis.colors)}');
    log.writeln('tags=${analysis.tags.join(",")}');
    log.writeln('sampled=${analysis.sampled?.swatches ?? '无'}');

    // 2) 拼成配方输入（页面里就是这一段进 generateSkinBatch）
    final clause = analysis.toRecipePromptClause();
    File('$_out/${name}_clause.txt').writeAsStringSync(clause);

    // 3) 出配方：allowPreset=false 与页面一致（图不能被内置预设顶掉）
    final engine = EngineConfig()
      ..apiKey = key
      ..baseUrl = base
      ..model = recipeModel
      ..temperature = 0.3;
    final sw2 = Stopwatch()..start();
    final batch = await generateSkinBatch(
      engine,
      clause,
      count: 1,
      modelOverride: recipeModel,
      allowPreset: false,
      timeout: const Duration(minutes: 4),
    );
    final o = batch.single;
    log.writeln('配方 ${sw2.elapsedMilliseconds}ms · ok=${o.ok} '
        'fromPreset=${o.fromPreset}');
    if (!o.ok) {
      log.writeln('[配方失败] ${o.error}');
      File('$_out/$name.txt').writeAsStringSync(log.toString());
      fail('配方失败：${o.error}');
    }
    final recipe = o.recipe!;
    File('$_out/$name.json').writeAsStringSync(jsonEncode(recipe.toJson()));
    log.writeln('outer=${jsonEncode(recipe.toJson()['outer'])}');
    log.writeln('body=${jsonEncode(recipe.toJson()['body'])}');

    // 4) 本机按 UV 画：lockTone + lockOuter 与页面一致（图是事实，配额让位）
    File('$_out/$name.png').writeAsBytesSync(
        await paintPixelSkin(recipe, lockTone: true, lockOuter: true));
    log.writeln('drawn: $name.png');

    File('$_out/$name.txt').writeAsStringSync(log.toString());
    // ignore: avoid_print
    print(log.toString());
  }, timeout: const Timeout(Duration(minutes: 15)));
}