// 单模型假设验证：让多模态模型「看图 + 用配方提示词 + 直接出 SkinRecipe JSON」。
//
// 要看三件事：
//   1) 4.3 万字符的配方提示词 + 一张图，模型还能不能守住 JSON 格式；
//   2) 出来的 palette / body / legs / outer 完整度比 DeepSeek 差多少；
//   3) 一次调用要多久。
//
//   $env:REF='build\probe_cos2.jpg'; $env:NAME='ultraman'; $env:AB_KEY=...
//   $env:VLMODEL='Qwen/Qwen3-VL-32B-Instruct'
//   flutter test tools\vl_recipe_direct.dart
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:mc_localizer_flutter/core/recipe_generator.dart';
import 'package:mc_localizer_flutter/core/skin_recipe.dart';
import 'package:mc_localizer_flutter/launcher/pixel_skin_painter.dart';

const String _out = 'build/vl_direct';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('单模型：看图直出配方', () async {
    HttpOverrides.global = null;
    final ref = Platform.environment['REF'] ?? 'build/probe_cos2.jpg';
    final name = Platform.environment['NAME'] ?? 'ref';
    final key = Platform.environment['AB_KEY'] ?? '';
    final base =
        Platform.environment['AB_BASE'] ?? 'https://api.siliconflow.cn/v1';
    final model =
        Platform.environment['VLMODEL'] ?? 'Qwen/Qwen3-VL-32B-Instruct';
    if (key.isEmpty) fail('缺少 AB_KEY');
    Directory(_out).createSync(recursive: true);

    final bytes = File(ref).readAsBytesSync();
    final ext = ref.toLowerCase().endsWith('.png') ? 'png' : 'jpeg';
    final dataUrl = 'data:image/$ext;base64,${base64Encode(bytes)}';

    final payload = {
      'model': model,
      'temperature': 0.3,
      'max_tokens': 3000,
      'messages': [
        {'role': 'system', 'content': kRecipeGenSystem},
        {
          'role': 'user',
          'content': [
            {'type': 'image_url', 'image_url': {'url': dataUrl}},
            {
              'type': 'text',
              'text': 'Design a Minecraft pixel skin that matches the '
                  'character in this image. Body type: male, classic '
                  '(Steve) model. Follow the required JSON schema exactly.',
            },
          ],
        },
      ],
    };

    final sw = Stopwatch()..start();
    final resp = await http.post(
      Uri.parse('${base.replaceAll(RegExp(r'/+$'), '')}/chat/completions'),
      headers: {
        'Authorization': 'Bearer $key',
        'Content-Type': 'application/json',
      },
      body: jsonEncode(payload),
    ).timeout(const Duration(minutes: 4));
    sw.stop();

    final log = StringBuffer();
    log.writeln('model=$model  http=${resp.statusCode}  ${sw.elapsedMilliseconds}ms');
    if (resp.statusCode != 200) {
      log.writeln(utf8.decode(resp.bodyBytes, allowMalformed: true));
      File('$_out/${name}_direct.txt').writeAsStringSync(log.toString());
      // ignore: avoid_print
      print(log.toString());
      fail('HTTP ${resp.statusCode}');
    }
    final j = jsonDecode(utf8.decode(resp.bodyBytes)) as Map;
    final content =
        ((j['choices'] as List).first as Map)['message']['content'] as String;
    log.writeln('usage=${jsonEncode(j['usage'])}');
    log.writeln('content_chars=${content.length}');
    File('$_out/${name}_raw.txt').writeAsStringSync(content);

    try {
      final r =
          normalizeEnumFields(ensureInnerDetail(parseRecipeResponse(content)));
      final rj = r.toJson();
      final palette = (rj['palette'] as Map);
      final body = (rj['body'] as Map);
      final legs = (rj['legs'] as Map);
      final outer = (rj['outer'] as Map?) ?? {};
      log.writeln('PARSED ok  name=${r.name}');
      log.writeln('palette(${palette.length})=${jsonEncode(palette)}');
      log.writeln('body=${jsonEncode(body)}');
      log.writeln('legs=${jsonEncode(legs)}');
      log.writeln('outer=${jsonEncode(outer)}');
      final inner = [body['inner'], body['base'], body['chest']]
          .where((e) => e is String && e.isNotEmpty)
          .toSet();
      log.writeln('inner_slots=${inner.length} '
          'outer_jacket=${outer['jacket']} style=${outer['garmentStyle']}');
      File('$_out/${name}.json').writeAsStringSync(jsonEncode(rj));
      File('$_out/${name}.png')
          .writeAsBytesSync(await paintPixelSkin(r, lockTone: true));
    } catch (e) {
      log.writeln('PARSE_FAIL $e');
    }
    File('$_out/${name}_direct.txt').writeAsStringSync(log.toString());
    // ignore: avoid_print
    print(log.toString());
  }, timeout: const Timeout(Duration(minutes: 12)));
}
