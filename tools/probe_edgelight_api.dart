// 快速探针：edgeLight 多数票验证为什么从第 4 条起全部拿不到票。
// 单条样本跑 2 次，打印每次的完整异常栈和耗时，定位是限流/超时/鉴权/额度。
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
  test('探针', () async {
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
    final engine = EngineConfig()
      ..apiKey = key
      ..baseUrl = base
      ..model = model.isEmpty ? 'deepseek-ai/DeepSeek-V4.1-Flash' : model;
    final expandCfg = PromptExpandConfig.fromImageApi(
      ImageApiConfig(
        provider: 'siliconflow',
        baseUrl: base,
        t2iModel: '',
        i2iModel: '',
        apiKey: key,
      ),
      modelOverride: pick(['imageApiExpandModel']).isEmpty
          ? null
          : pick(['imageApiExpandModel']),
    );
    // ignore: avoid_print
    print('配置: model=${engine.model} base=$base expandModel=${expandCfg.model}');

    const text = '穿厚重毛皮大衣的猎人，毛领蓬松，皮革护腕';
    final expander = PromptExpander(timeout: const Duration(seconds: 180));
    for (var i = 1; i <= 2; i++) {
      final t = DateTime.now();
      try {
        final brief = await expander.expand(expandCfg, text);
        // ignore: avoid_print
        print('第 $i 次扩写 OK ${DateTime.now().difference(t).inSeconds}s '
            'len=${brief.length}');
        final rec = await generateRecipeFromEngine(engine, brief,
            timeout: const Duration(seconds: 180));
        // ignore: avoid_print
        print('第 $i 次配方 OK ${DateTime.now().difference(t).inSeconds}s '
            'edgeLight=${rec.outer.edgeLight}');
      } catch (e, st) {
        // ignore: avoid_print
        print('第 $i 次失败 ${DateTime.now().difference(t).inSeconds}s '
            'type=${e.runtimeType} msg=${e.toString()}');
        // ignore: avoid_print
        print('stack: ${st.toString().split("\n").take(5).join(" | ")}');
      }
    }
  }, timeout: const Timeout(Duration(minutes: 12)));
}
