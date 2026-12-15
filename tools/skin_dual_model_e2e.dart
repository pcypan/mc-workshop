// 双模型链路实跑：图像模型出立绘 → 采配色 → 配方模型带/不带配色约束各出一版。
//
// 用法（Key 只从环境变量进，不落盘）：
//   AB_KEY=... flutter test tools\skin_dual_model_e2e.dart
//
// 输出：
//   build\dual\pose.png          图像模型画的原图
//   build\dual\A\<name>.png      无配色约束
//   build\dual\B\<name>.png      带配色约束（palette clause 拼进描述）
//   build\dual\report.txt        耗时、配色、两次配方差异
//
// 用 flutter test 跑的原因同 skin_gen_e2e.dart：paintPixelSkin 与 PNG 编码要 dart:ui。
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/engines.dart';
import 'package:mc_localizer_flutter/core/image_api.dart';
import 'package:mc_localizer_flutter/core/recipe_generator.dart';
import 'package:mc_localizer_flutter/core/skin_image_channel.dart';
import 'package:mc_localizer_flutter/core/skin_recipe.dart';
import 'package:mc_localizer_flutter/launcher/pixel_skin_painter.dart';

const String _out = 'build/dual';
const String _name = 'iron_man';
const String _desc = 'Iron Man, Tony Stark red and gold powered armor suit, '
    'gold faceplate with glowing slit eyes, full body, standing';

Future<void> _dump64(SkinRecipe r, String path, {bool lockTone = false}) async {
  final png = await paintPixelSkin(r, lockTone: lockTone);
  File(path).writeAsBytesSync(png);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('双模型：图像取色 + 配方对比', () async {
    HttpOverrides.global = null;

    final key = Platform.environment['AB_KEY'] ?? '';
    final base = Platform.environment['AB_BASE'] ??
        'https://api.siliconflow.cn/v1';
    final model =
        Platform.environment['AB_MODEL'] ?? 'deepseek-ai/DeepSeek-V4.1-Flash';
    if (key.isEmpty) fail('缺少 AB_KEY');

    Directory('$_out/A').createSync(recursive: true);
    Directory('$_out/B').createSync(recursive: true);
    final log = StringBuffer();

    // ---- 1) 图像模型出立绘 ----
    final imgCfg = ImageApiConfig(
      provider: 'siliconflow',
      baseUrl: base,
      t2iModel: 'Kwai-Kolors/Kolors',
      i2iModel: '',
      apiKey: key,
    );
    log.writeln('图像模型: ${imgCfg.t2iModel}');
    final sw1 = Stopwatch()..start();
    Uint8List? pose;
    try {
      pose = await ImageApiClient(timeout: const Duration(seconds: 180))
          .textToImage(
        imgCfg,
        'Full body front-facing character reference sheet of $_desc, '
        'standing straight, flat cel-shaded colors, clean solid block '
        'shading, no gradients, plain white background, game character '
        'design sheet style',
        negativePrompt: 'text, watermark, logo, multiple characters, '
            'back view, cropped head, blurred, photorealistic background',
      );
      File('$_out/pose.png').writeAsBytesSync(pose);
      log.writeln('[出图] ${sw1.elapsedMilliseconds}ms  ${pose.length} bytes');
    } catch (e) {
      log.writeln('[出图失败] $e');
    }

    // ---- 2) 本地采配色 ----
    SkinImagePalette? palette;
    if (pose != null) {
      palette = await paletteFromPng(pose);
      log.writeln('[配色] ${palette?.swatches ?? "无"}');
    }
    if (palette == null || palette.isEmpty) {
      File('$_out/report.txt').writeAsStringSync(log.toString());
      fail('没采到配色，报告见 $_out/report.txt');
    }

    // ---- 3) 两次配方 ----
    final engine = EngineConfig()
      ..apiKey = key
      ..baseUrl = base
      ..model = model
      ..temperature = 0.3;

    Future<SkinRecipe?> gen(String tag, String desc,
        {bool lockTone = false}) async {
      final sw = Stopwatch()..start();
      try {
        final r = await generateRecipeFromEngine(
          engine,
          desc,
          modelOverride: model,
          timeout: const Duration(minutes: 4),
        );
        await _dump64(r, '$_out/$tag/$_name.png', lockTone: lockTone);
        final j = r.toJson();
        File('$_out/$tag/$_name.json')
            .writeAsStringSync(jsonEncode(j));
        log.writeln('[$tag] ${sw.elapsedMilliseconds}ms lockTone=$lockTone');
        log.writeln('[$tag] palette=${jsonEncode(j['palette'])}');
        log.writeln('[$tag] body=${jsonEncode(j['body'])}');
        log.writeln('[$tag] legs=${jsonEncode(j['legs'])}');
        return r;
      } catch (e) {
        log.writeln('[$tag 失败] $e');
        return null;
      }
    }

    // A：无配色约束，走原有明暗配额（现状基准）
    final a = await gen('A', _desc);
    // B：带图像模型采到的配色，且跳过明暗配额（品牌色不再被 hash 洗掉）
    final b = await gen('B', '$_desc\n\n${palette.toPromptClause()}',
        lockTone: true);
    // A2：同一份 A 配方，只把配额关掉 —— 用来分离「约束」与「配额」各自的作用
    if (a != null) {
      Directory('$_out/A2').createSync(recursive: true);
      await _dump64(a, '$_out/A2/$_name.png', lockTone: true);
      log.writeln('[A2] 同 A 配方，仅 lockTone=true');
    }

    log.writeln('A 成功=${a != null}  B 成功=${b != null}');
    File('$_out/report.txt').writeAsStringSync(log.toString());
    // ignore: avoid_print
    print(log.toString());
  }, timeout: const Timeout(Duration(minutes: 12)));
}
