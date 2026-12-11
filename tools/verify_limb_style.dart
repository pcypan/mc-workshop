// v13 第二步验证：limbStyle 槽是否真的被模型读到、并且传到了配方。
//
// ## 为什么必须走「扩写 + 配方生成」两段，不能只测扩写
//
// 扩写里写了 limbStyle 槽只证明提示词发出去了。真正的问题是链路的后半段：
//   扩写输出 limbStyle=short  →  配方模型读到它  →  写出 outer.armStyle="short"
// 中间任何一环断了，前面的工作都是白费。所以这里跑完整两段。
//
// ## 【链路顺序的坑】
//
// generateRecipeFromEngine 自己**不做扩写**，它接收的 character 就是要送进
// 配方提示词的文本。生产链路（skin_craft_page.dart:482,500）是先
// sourceText = expanded 再传进去。这里必须复现同一顺序，否则量的还是
// 「原始短输入 → 配方」那条老路，跟槽位毫无关系。
//
// ## 每条样本一个独立 test
//
// 一段扩写 + 一段配方生成，单条就可能接近 60 秒（flutter test 默认单测超时）。
// 合成一个大 test 会在中途被打断、后面的样本根本跑不到。拆开既能各自设超时，
// 也能用 --plain-name 单独重跑失败的那条。
//
// 用法：
//   flutter test tools/verify_limb_style.dart                    # 全跑
//   flutter test tools/verify_limb_style.dart --plain-name tshirt # 只跑一条
library;

import 'dart:convert';
import 'dart:io';

import 'package:mc_localizer_flutter/core/engines.dart';
import 'package:mc_localizer_flutter/core/image_api.dart';
import 'package:mc_localizer_flutter/core/prompt_expander.dart';
import 'package:mc_localizer_flutter/core/recipe_generator.dart';
import 'package:test/test.dart';

const String _configPath =
    r'C:\Users\asus\AppData\Roaming\com.example\mc_localizer_gen3\config.json';

/// 样本分两组：应当触发 short 的，和应当**不**触发的对照组。
const List<({String id, String text, String expect})> _samples = [
  // —— 应当 short：描述里明确提到短袖/短裤/露臂 ——
  (id: 'tshirt', text: '穿白色T恤和蓝色短裤的少年，短发', expect: 'short'),
  (id: 'swim', text: '穿泳裤的沙滩救生员，赤膊，红色泳帽', expect: 'short'),
  (id: 'barbarian', text: '肌肉发达的野蛮人战士，只穿皮短裤，赤裸上身', expect: 'short'),
  // —— 对照组：长装，不该变 short ——
  (id: 'robe', text: '穿深蓝色长袍的老法师，长发白须，手持法杖', expect: 'long'),
  (id: 'plate', text: '全身银色板甲的重装骑士，红色披风', expect: 'long'),
];

const List<String> _limbValues = ['auto', 'short', 'full', 'sleeve'];

({EngineConfig engine, PromptExpandConfig expand}) _cfg() {
  final cfgJson =
      jsonDecode(File(_configPath).readAsStringSync()) as Map<String, dynamic>;
  String pick(List<String> keys) {
    for (final k in keys) {
      final v = cfgJson[k];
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
  final expand = PromptExpandConfig.fromImageApi(
    ImageApiConfig(
      provider: 'siliconflow',
      baseUrl: base,
      t2iModel: '',
      i2iModel: '',
      apiKey: key,
    ),
    modelOverride: model.isEmpty ? null : model,
  );
  return (engine: engine, expand: expand);
}

/// 单条样本的完整链路检查。
Future<({String limb, String arm, String leg})> _runOne(
    ({String id, String text, String expect}) s) async {
  final c = _cfg();
  final brief = await PromptExpander().expand(c.expand, s.text);
  final limbMatch =
      RegExp(r'^\s*limbStyle\s*=\s*([A-Za-z]+)', multiLine: true)
          .firstMatch(brief);
  final limb = limbMatch?.group(1) ?? '<缺槽>';

  final recipe = await generateRecipeFromEngine(
    c.engine,
    brief,
    modelOverride: c.engine.model,
  );
  return (limb: limb, arm: recipe.outer.armStyle, leg: recipe.outer.legStyle);
}

void main() {
  for (final s in _samples) {
    test('${s.id} (期望 ${s.expect})', () async {
      final r = await _runOne(s);

      // ignore: avoid_print
      print('\n=== ${s.id} (期望 ${s.expect}) ===');
      // ignore: avoid_print
      print('  扩写 limbStyle = ${r.limb}');
      // ignore: avoid_print
      print('  配方 armStyle = ${r.arm}   legStyle = ${r.leg}');

      expect(_limbValues.contains(r.limb), isTrue,
          reason: '${s.id} limbStyle 取值非法: ${r.limb}');

      if (s.expect == 'short') {
        final isShort = r.arm == 'short' || r.leg == 'short';
        // ignore: avoid_print
        print('  → ${isShort ? "✓ 已落成 short" : "✗ 未落成 short"}');
        expect(isShort, isTrue,
            reason: '${s.id} 应短装，但 armStyle=${r.arm} legStyle=${r.leg}');
      } else {
        final polluted = r.arm == 'short' || r.leg == 'short';
        // ignore: avoid_print
        print('  → 对照：${polluted ? "✗ 被误判成 short" : "✓ 未被污染"}');
        expect(polluted, isFalse,
            reason: '${s.id} 是长装，却被判成 short（arm=${r.arm} leg=${r.leg}）');
      }
    }, timeout: const Timeout(Duration(minutes: 3)));
  }
}
