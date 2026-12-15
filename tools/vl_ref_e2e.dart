// 图片参考链路实跑：本地参考图 → 采色 + 视觉模型描述 → 配方 → 64×64。
//
// 用法（描述先在外部拿好，避免测试里再写一套 HTTP 客户端）：
//   $env:REF='build\probe_cos2.jpg'
//   $env:DESC='build\probe_cos2.desc.json'
//   $env:NAME='ultraman'
//   $env:AB_KEY=...
//   flutter test tools\vl_ref_e2e.dart
//
// 输出：
//   build\vl_ref\<name>_lock.png   描述+配色，跳过明暗配额
//   build\vl_ref\<name>_tone.png   描述+配色，走来时配额
//   build\vl_ref\report.txt
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/engines.dart';
import 'package:mc_localizer_flutter/core/recipe_generator.dart';
import 'package:mc_localizer_flutter/core/skin_image_channel.dart';
import 'package:mc_localizer_flutter/launcher/pixel_skin_painter.dart';

const String _out = 'build/vl_ref';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('参考图 → 配方 → 皮肤', () async {
    HttpOverrides.global = null;
    final refPath = Platform.environment['REF'] ?? '';
    final descPath = Platform.environment['DESC'] ?? '';
    final name = Platform.environment['NAME'] ?? 'ref';
    final key = Platform.environment['AB_KEY'] ?? '';
    final base = Platform.environment['AB_BASE'] ?? 'https://api.siliconflow.cn/v1';
    final model =
        Platform.environment['AB_MODEL'] ?? 'deepseek-ai/DeepSeek-V4.1-Flash';
    if (key.isEmpty) fail('缺少 AB_KEY');
    if (refPath.isEmpty) fail('缺少 REF');

    Directory(_out).createSync(recursive: true);
    final log = StringBuffer();

    final desc = jsonDecode(File(descPath).readAsStringSync())
        as Map<String, dynamic>;
    final descEn = (desc['description_en'] ?? '').toString();
    log.writeln('subject=${desc['subject']} gender=${desc['gender_hint']}');
    log.writeln('desc=$descEn');

    final palette = await paletteFromPng(File(refPath).readAsBytesSync());
    log.writeln('palette=${palette?.swatches ?? '无'}');

    final prompt = palette == null || palette.isEmpty
        ? descEn
        : '$descEn\n\n${palette.toPromptClause()}';
    File('$_out/${name}_prompt.txt').writeAsStringSync(prompt);

    final engine = EngineConfig()
      ..apiKey = key
      ..baseUrl = base
      ..model = model
      ..temperature = 0.3;

    final sw = Stopwatch()..start();
    try {
      final r = await generateRecipeFromEngine(
        engine,
        prompt,
        modelOverride: model,
        timeout: const Duration(minutes: 4),
      );
      log.writeln('recipe ${sw.elapsedMilliseconds}ms');
      File('$_out/${name}.json').writeAsStringSync(jsonEncode(r.toJson()));
      log.writeln('palette=${jsonEncode(r.toJson()['palette'])}');
      log.writeln('body=${jsonEncode(r.toJson()['body'])}');
      File('$_out/${name}_lock.png')
          .writeAsBytesSync(await paintPixelSkin(r, lockTone: true));
      File('$_out/${name}_tone.png')
          .writeAsBytesSync(await paintPixelSkin(r));
      log.writeln('drawn: ${name}_lock.png / ${name}_tone.png');
    } catch (e) {
      log.writeln('[配方失败] $e');
    }
    File('$_out/report.txt').writeAsStringSync(log.toString());
    // ignore: avoid_print
    print(log.toString());
  }, timeout: const Timeout(Duration(minutes: 12)));
}
