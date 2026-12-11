// 分离实验：edgeLight 的判据到底在哪一层生效。
//
// 背景：扩写槽已改成「决策+判据+代价」（厚布/皮革/毛皮→true，
// 板甲/紧身/近白→false），但配方提示词正文（recipe_generator.dart:152）
// 和自检第 11 条仍是旧文案「edgeLight 只在近白主体为 false」。
//
// eyeStyle 的教训：判据加错层 = 白加。若断点在配方层，那么在扩写槽上
// 怎么写判据，板甲最终仍会被配方模型拉回 true。
//
// 分离方法（两条路对比，各跑一次完整两段 / 一段）：
//   路径 A（完整链路）：散文 → 扩写器（产出 edgeLight 槽）→ 配方模型 → edgeLight
//   路径 B（绕过扩写）：散文 → 配方模型（直接喂，不经扩写）→ edgeLight
//
// 判读：
//   - 若 A 的板甲/紧身 = false、B 的板甲/紧身 = true
//     → 断点在配方层：扩写槽给了 false，但配方正文把它拉回 true。
//       必须改配方提示词 + 自检第 11 条，否则多数票验证会白跑。
//   - 若 A、B 都能给出正确的 true/false
//     → 判据两层都通，可以直接进多数票验证。
//   - 若 A、B 都错
//     → 判据本身或样本有问题，需要重新设计。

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

  // 4 条：2 条按判据应 true（厚布/皮革），2 条应 false（板甲/紧身）。
  // 刻意不写近白样本——旧文案对近白本来就判 false，测不出两层差异。
  const cases = <(String, String, bool)>[
    ('fur', '一名穿着厚重毛皮大衣的北方猎人，毛领蓬松，穿雪山靴', true),
    ('leather', '一名皮革匠人，穿厚棕色皮革围裙和皮夹克，袖口卷起', true),
    ('plate', '一名全身板甲的骑士，抛光钢制盔甲覆盖躯干和四肢，金属护肩', false),
    ('tight', '一名穿黑色紧身弹力衣的跑者，衣服贴身无褶皱', false),
  ];

  test('edgeLight 判据分层诊断', () async {
    if (!ready) {
      // ignore: avoid_print
      print('SKIP: 无配置');
      return;
    }
    final expander = PromptExpander(timeout: const Duration(seconds: 180));

    // ignore: avoid_print
    print('\n${'样本'.padRight(10)} ${'期望'.padLeft(6)} '
        '${'A完整链路'.padLeft(12)} ${'A槽值'.padLeft(8)} '
        '${'B绕过扩写'.padLeft(12)}');
    for (final (name, text, expected) in cases) {
      var aSlot = '(缺)';
      var aVal = 'ERR';
      var bVal = 'ERR';

      try {
        // 路径 A：完整链路
        final brief = await expander.expand(expandCfg, text);
        aSlot = RegExp(r'^\s*edgeLight\s*=\s*(\S+)', multiLine: true)
                .firstMatch(brief)
                ?.group(1) ??
            '(缺)';
        final recA = await generateRecipeFromEngine(engine, brief,
            timeout: const Duration(seconds: 180));
        aVal = recA.outer.edgeLight.toString();
      } catch (e) {
        aVal = 'ERR:${e.toString().substring(0, 40)}';
      }

      try {
        // 路径 B：散文直喂配方，绕过扩写。
        // 用一段最简 brief，确保配方模型不会从 brief 里读到 edgeLight 槽，
        // 只能靠配方提示词正文自己判断。
        final plainBrief = '角色描述：$text\n\n请按系统要求输出配色方案。';
        final recB = await generateRecipeFromEngine(engine, plainBrief,
            timeout: const Duration(seconds: 180));
        bVal = recB.outer.edgeLight.toString();
      } catch (e) {
        bVal = 'ERR:${e.toString().substring(0, 40)}';
      }

      // ignore: avoid_print
      print('$name ${expected.toString().padLeft(6)} '
          '${aVal.padLeft(12)} ${aSlot.padLeft(8)} ${bVal.padLeft(12)}');
    }
  }, timeout: const Timeout(Duration(minutes: 20)));
}
