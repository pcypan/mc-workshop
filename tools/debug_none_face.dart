// 诊断：模型到底为什么把"无脸头部"判成 visor。
//
// 前面的验证显示 golem/statue 都判 visor，判据明确写了 none 也不管用。
// 这里把**模型原始返回**打出来，看它给的是 visor 还是压根没给（回退默认值）。
//
// 两种可能必须分开：
//   ① 模型明确 output 了 visor —— 那是理解问题，要靠改措辞/样本
//   ② 模型没给 eyeStyle —— 那是回退到默认值 'detailed'... 但结果是 visor，
//      所以不可能是回退。除非某个后处理把它改成了 visor。
//
// 另外测一条极端样本："没有头"、"只有一个圆球"，看是否也无法得到 none。

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/engines.dart';
import 'package:mc_localizer_flutter/core/image_api.dart';
import 'package:mc_localizer_flutter/core/prompt_expander.dart';
import 'package:mc_localizer_flutter/core/recipe_generator.dart';

const String _configPath =
    r'C:\Users\asus\AppData\Roaming\com.example\mc_localizer_gen3\config.json';

void main() {
  late EngineConfig engine;
  var ready = false;

  setUpAll(() {
    final f = File(_configPath);
    if (!f.existsSync()) return;
    final cfg = jsonDecode(f.readAsStringSync()) as Map<String, dynamic>;
    String pick(List<String> keys) {
      for (final k in keys) {
        final v = cfg[k];
        if (v is String && v.trim().isNotEmpty) return v.trim();
      }
      return '';
    }

    final key = pick(['skinApiKey', 'openaiKey']);
    final base = pick(['skinApiBase', 'openaiBase']);
    final model = pick(['skinApiExpandModel', 'openaiModel']);
    if (key.isEmpty) return;
    engine = EngineConfig()
      ..apiKey = key
      ..baseUrl = base
      ..model = model.isEmpty ? 'deepseek-ai/DeepSeek-V4.1-Flash' : model;
    ready = true;
  });

  test('诊断 none 为何不出现', () async {
    if (!ready) {
      // ignore: avoid_print
      print('SKIP');
      return;
    }
    const cases = [
      '一个整个头部光滑空白、没有任何面部特征的石头傀儡，不会说话',
      '一个完全没有脸的白色圆球形状的机器人，头部是一个光滑的球体',
      '一个无头的骑士，铠甲领口以上什么都没有',
    ];

    for (final text in cases) {
      try {
        final raw = await generateRecipeFromEngine(engine, text,
            timeout: const Duration(seconds: 100), temperature: 0);
        // ignore: avoid_print
        print('--- 输入: $text');
        // ignore: avoid_print
        print('    直接给散文(不经扩写): eyeStyle=${raw.head.eyeStyle}');
        File('D:/MCWorkshop/_diag_${text.hashCode}.json')
            .writeAsStringSync(jsonEncode(raw.toJson()));
      } catch (e) {
        // ignore: avoid_print
        print('    失败: $e');
      }
    }
  }, timeout: const Timeout(Duration(minutes: 10)));
}
