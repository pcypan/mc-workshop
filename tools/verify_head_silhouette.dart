// 验证「头部剪影字段判据」是否真的让模型填对。
//
// 背景（2026-12-11）：`head.crestStyle` 在提示词 schema 里只列了枚举值，
// 正文从没说过什么时候该用，于是 208 份开发期配方里 23.6% 直接缺失、
// 65.4% 是 none。加判据后必须实测「兽耳角色是否真的出 horns」。
//
// 判据样本刻意选成「模型很容易偷懒写 none」的类型：
//   cat_girl  - 猫耳少女（必须 horns）
//   oni       - 鬼角（必须 horns）
//   mohawk    - 莫西干（必须是 center 或 stripe，不能 none）
//   circlet   - 精灵额冠（stripe 或 foreheadGem）
//   plain     - 光头老兵（必须 none，防过度发明）
//               注意不能用「戴安全帽的工人」做对照：安全帽本身的横向条纹
//               让模型判 stripe 是**合法决策**，实测就踩过这个假阳性。
//
// 用法：flutter test tools/verify_head_silhouette.dart

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/engines.dart';
import 'package:mc_localizer_flutter/core/image_api.dart';
import 'package:mc_localizer_flutter/core/prompt_expander.dart';
import 'package:mc_localizer_flutter/core/recipe_generator.dart';

const String _configPath =
    r'C:\Users\asus\AppData\Roaming\com.example\mc_localizer_gen3\config.json';

const double _temperature = 0;

/// 每条的期望。`any` 表示「不能是 none / 不能缺失」，具体取哪个值不重要。
const List<({String id, String text, String slot, List<String> want})> _cases = [
  (
    id: 'cat_girl',
    text: '猫耳少女，白色短发，穿青色和服，腰间系红绳',
    slot: 'crestStyle',
    want: ['horns'],
  ),
  (
    id: 'oni',
    text: '红皮肤的鬼族战士，头上有两只黑角，穿虎皮盔甲',
    slot: 'crestStyle',
    want: ['horns'],
  ),
  (
    id: 'mohawk',
    text: '莫西干发型的朋克乐手，皮夹克，铆钉项圈',
    slot: 'crestStyle',
    want: ['center', 'stripe'],
  ),
  (
    id: 'circlet',
    text: '戴银色额冠的精灵弓箭手，金色长发，绿色斗篷',
    slot: 'crestStyle',
    want: ['stripe', 'center'],
  ),
  (
    id: 'plain',
    text: '光头的老兵，脸上有刀疤，穿灰色麻布短衫，不戴任何帽子',
    slot: 'crestStyle',
    want: ['none'],
  ),
];

void main() {
  late EngineConfig engine;
  late PromptExpandConfig expandCfg;

  setUpAll(() {
    final cfg =
        jsonDecode(File(_configPath).readAsStringSync()) as Map<String, dynamic>;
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
    engine = EngineConfig()
      ..apiKey = key
      ..baseUrl = base
      ..model =
          model.isEmpty ? 'deepseek-ai/DeepSeek-V4.1-Flash' : model;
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
  });

  for (final c in _cases) {
    // 默认 30 秒不够：扩写 + 配方两段网络调用实测约 60–90 秒一条。
    test('head silhouette - ${c.id}', timeout: const Timeout(Duration(minutes: 6)), () async {
      final expander = PromptExpander(timeout: const Duration(seconds: 180));
      final expanded = await expander.expand(expandCfg, c.text,
          temperature: _temperature);
      final rec = await generateRecipeFromEngine(engine, expanded,
          timeout: const Duration(seconds: 180), temperature: _temperature);
      File('D:/MCWorkshop/_hs_${c.id}.json')
          .writeAsStringSync(jsonEncode(rec.toJson()));

      final got = c.slot == 'crestStyle'
          ? rec.head.crestStyle
          : rec.outer.hatStyle;
      final ok = c.want.contains(got);
      // ignore: avoid_print
      print('${c.id}: ${c.slot}=$got 期望=${c.want.join('|')} '
          '${ok ? 'PASS' : 'FAIL'}  '
          'hat=${rec.outer.hatStyle} gem=${rec.head.foreheadGem} '
          'glassesStyle=${rec.outer.glassesStyle}');
      expect(ok, isTrue,
          reason: '${c.id} 的 ${c.slot} 得到 "$got"，期望 ${c.want.join('/')}');
    });
  }
}
