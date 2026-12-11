// 单条快速验证：无脸傀儡该判 eyeStyle=none，而不是 visor。
//
// 为什么单独开一个：全量 14 条跑一轮要 20+ 分钟，而这里只改了一条判据，
// 只需要确认那一条。全量留到判据稳定后再跑。
//
// ## 这条判据踩过的两个坑
//
// 1. **none 和 oval 两档都把 mannequin 当例子** —— 同一个词出现在两个
//    互斥取值里，模型当然挑错。已把 mannequin 从 oval 移除。
// 2. **原样本写「没有五官的白色人台模特」** —— "白色"会被读成白色面罩，
//    模型判 visor 有一半是措辞歧义。已改成「整个头部光滑空白的石头傀儡」。

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/engines.dart';
import 'package:mc_localizer_flutter/core/image_api.dart';
import 'package:mc_localizer_flutter/core/prompt_expander.dart';
import 'package:mc_localizer_flutter/core/recipe_generator.dart';

const String _configPath =
    r'C:\Users\asus\AppData\Roaming\com.example\mc_localizer_gen3\config.json';

const _cases = <String, String>{
  'golem': '一个整个头部光滑空白、没有任何面部特征的石头傀儡，不会说话',
  'statue': '一座纯白色的无面大理石雕像，头部没有任何面部刻画',
  // 对照：真正的面罩不能被误判成 none
  'mask': '一名全脸面罩的机甲驾驶员，面罩是深色单向玻璃，看不到脸',
  // 对照：普通角色不能被误判成 none
  'plain': '一个普通的年轻农民，棕色短发，粗布衣服',
};

/// 期望值。golem/statue 必须 none，mask 必须 visor，plain 必须 detailed。
const _expect = <String, String>{
  'golem': 'none',
  'statue': 'none',
  'mask': 'visor',
  'plain': 'detailed',
};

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
      modelOverride: model.isEmpty ? null : model,
    );
    ready = true;
  });

  test('无脸头部 -> none，面罩 -> visor', () async {
    if (!ready) {
      // ignore: avoid_print
      print('SKIP: 无配置');
      return;
    }
    final expander = PromptExpander(timeout: const Duration(seconds: 100));
    final got = <String, String>{};

    for (final e in _cases.entries) {
      var style = '<失败>';
      for (var a = 0; a < 2; a++) {
        try {
          final brief = await expander.expand(expandCfg, e.value,
              temperature: 0);
          final rec = await generateRecipeFromEngine(engine, brief,
              timeout: const Duration(seconds: 100), temperature: 0);
          style = rec.head.eyeStyle;
          break;
        } catch (_) {
          // 重试一次
        }
      }
      got[e.key] = style;
      final exp = _expect[e.key]!;
      // ignore: avoid_print
      print('${e.key.padRight(8)} eyeStyle=$style  期望=$exp  '
          '${style == exp ? 'PASS' : 'FAIL'}');
    }

    for (final e in _expect.entries) {
      expect(got[e.key], e.value, reason: '${e.key} 期望 ${e.value}');
    }
  }, timeout: const Timeout(Duration(minutes: 15)));
}
