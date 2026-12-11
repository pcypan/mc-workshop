// 分离实验：limbStyle=sleeve 的判据断点在哪一层。
//
// 背景：配方提示词已有 limbStyle=sleeve -> armStyle/legStyle=sleeve 的映射表，
// 扩写槽 limbStyle 枚举也列了 sleeve，但判词只解释「sleeve 是什么」
// （shows a 1px inner edge），没说「什么时候该选它」。对比 short/full
// 都有明确触发条件，sleeve 是一个无决策理由的选项 → 实测从未被选中。
//
// eyeStyle=none 的教训：判据加错层 = 白加。先做分离实验分清
// 「配方层不听 sleeve」还是「扩写槽没产出 sleeve」，再决定改哪层。
//
// 分离方法（两条路对比）：
//   路径 A（完整链路）：散文 → 扩写器（产出 limbStyle 槽）→ 配方 → armStyle
//   路径 B（绕过扩写）：散文 → 配方模型（直接喂）→ armStyle
//
// 判读：
//   - A 的宽袖 = sleeve、B 的宽袖 = sleeve → 两层都通，可直接补多数票验证
//   - A 的宽袖 = full/auto、B 的宽袖 = sleeve → 断点在扩写槽，改上游判据
//   - A、B 都不是 sleeve → 配方层也不听，两层都要改
// 另设紧身样本做对照：它必须稳定 full，防止「给所有角色开 sleeve」的误用。
//
// 用法：flutter test tools/debug_sleeve_layer.dart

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
  late PromptExpandConfig expandCfg;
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
    expandCfg = PromptExpandConfig.fromImageApi(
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
    ready = true;
  });

  // (name, text, 期望 armStyle)
  const cases = <(String, String, String)>[
    ('kimono', '穿宽袖和服的少女，袖口宽大飘垂，能看到袖子内侧', 'sleeve'),
    ('robe', '身披宽大长袍的学者，袖筒宽松，衣袖随动作摆动', 'sleeve'),
    ('tight', '穿黑色紧身弹力衣的跑者，衣服贴身无褶皱', 'full'),
  ];

  test('sleeve 判据分层诊断', () async {
    if (!ready) {
      // ignore: avoid_print
      print('SKIP: 无配置');
      return;
    }
    final expander = PromptExpander(timeout: const Duration(seconds: 180));

    // ignore: avoid_print
    print('\n${'样本'.padRight(10)} ${'期望'.padLeft(8)} '
        '${'A完整链路'.padLeft(12)} ${'A槽值'.padLeft(10)} '
        '${'B绕过扩写'.padLeft(12)}');
    for (final (name, text, expected) in cases) {
      var aSlot = '(缺)';
      var aVal = 'ERR';
      var bVal = 'ERR';

      try {
        // 路径 A：完整链路
        final brief = await expander.expand(expandCfg, text);
        aSlot = RegExp(r'^\s*limbStyle\s*=\s*(\S+)', multiLine: true)
                .firstMatch(brief)
                ?.group(1) ??
            '(缺)';
        final recA = await generateRecipeFromEngine(engine, brief,
            timeout: const Duration(seconds: 180));
        aVal = recA.outer.armStyle;
      } catch (e) {
        aVal = 'ERR:${e.toString().substring(0, 40)}';
      }

      try {
        // 路径 B：散文直喂配方，绕过扩写。
        final plainBrief = '角色描述：$text\n\n请按系统要求输出配色方案。';
        final recB = await generateRecipeFromEngine(engine, plainBrief,
            timeout: const Duration(seconds: 180));
        bVal = recB.outer.armStyle;
      } catch (e) {
        bVal = 'ERR:${e.toString().substring(0, 40)}';
      }

      // ignore: avoid_print
      print('$name ${expected.padLeft(8)} '
          '${aVal.padLeft(12)} ${aSlot.padLeft(10)} ${bVal.padLeft(12)}');
    }
  }, timeout: const Timeout(Duration(minutes: 20)));
}
