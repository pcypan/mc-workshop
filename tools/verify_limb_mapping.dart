// 验证「扩写器的 limbStyle / cuffStyle 槽，是否真的落到了配方 JSON 字段」。
//
// 背景（2026-12-11）：扩写器输出 `limbStyle=short` 与 `cuffStyle=frill`，
// 但配方提示词里这两条槽与 `outer.armStyle/legStyle/cuffStyle` 之间没有
// 明确的映射说明，208 份开发期配方里这三个字段 **100% 缺失**，于是
// 全部回退到 `auto`（由 garmentStyle 推导成实心长袖/长裤）。
// 结果：短袖角色画出来是长袖。这条验证就是钉住这个映射。
//
// 用法：flutter test tools/verify_limb_mapping.dart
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

/// 每条样本：期望的 armStyle/legStyle 与 cuffStyle。
/// leg/cuff 为 null 表示「该描述没约束这个部位，不下断言」（宽袖样本的腿/袖口）。
const List<({String id, String text, String arm, String? leg, String? cuff})>
    _cases = [
  (
    id: 'tshirt',
    text: '穿白色短袖T恤和牛仔裤的少年，黑色短发，运动鞋',
    arm: 'short',
    // 牛仔裤是长裤 —— 腿不该跟着手臂变短，armStyle/legStyle 是两个独立决策。
    leg: 'full',
    cuff: 'none',
  ),
  (
    id: 'shorts',
    text: '穿灰色背心和短裤的越野跑者，晒黑皮肤，头巾',
    arm: 'short',
    leg: 'short',
    cuff: 'none',
  ),
  (
    id: 'frill',
    text: '穿维多利亚风格洋装的少女，长袖袖口有白色褶边，金发',
    // 长袖洋装 -> 扩写器会给 limbStyle=full，四肢都应为 full。
    arm: 'full',
    leg: 'full',
    cuff: 'frill',
  ),
  (
    id: 'kimono',
    text: '穿宽袖和服的少女，袖口宽大飘垂，能看到袖子内侧',
    // 宽松/垂坠的袖筒 -> limbStyle=sleeve，让 4px 手臂挖出内边层次。
    // leg/cuff 不下断言：宽袖描述没约束下装，强求反而制造假失败。
    arm: 'sleeve',
    leg: null,
    cuff: null,
  ),
  (
    id: 'robe',
    text: '身披宽大长袍的学者，袖筒宽松，衣袖随动作摆动',
    // 「宽大长袍+袖筒宽松」最容易误判成 full，是 sleeve 判据的关键样本。
    arm: 'sleeve',
    leg: null,
    cuff: null,
  ),
  (
    id: 'longcoat',
    text: '穿黑色长风衣的侦探，内搭衬衫，长裤，皮鞋',
    arm: 'full',
    leg: 'full',
    // 长风衣是长袖，但袖口没有特意描写的褶边/束口 -> 不强求 cuffStyle。
    cuff: null,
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
  });

  for (final c in _cases) {
    test('limb mapping - ${c.id}',
        timeout: const Timeout(Duration(minutes: 6)), () async {
      final expander = PromptExpander(timeout: const Duration(seconds: 180));
      final expanded =
          await expander.expand(expandCfg, c.text, temperature: _temperature);
      final briefLimb = RegExp(r'^\s*limbStyle\s*=\s*(\S+)', multiLine: true)
              .firstMatch(expanded)
              ?.group(1) ??
          '(缺)';
      final briefCuff = RegExp(r'^\s*cuffStyle\s*=\s*(\S+)', multiLine: true)
              .firstMatch(expanded)
              ?.group(1) ??
          '(缺)';
      final rec = await generateRecipeFromEngine(engine, expanded,
          timeout: const Duration(seconds: 180), temperature: _temperature);
      File('D:/MCWorkshop/_lm_${c.id}.json')
          .writeAsStringSync(jsonEncode(rec.toJson()));

      final gotArm = rec.outer.armStyle;
      final gotLeg = rec.outer.legStyle;
      final gotCuff = rec.outer.cuffStyle;
      final armOk = gotArm == c.arm;
      final legOk = c.leg == null || gotLeg == c.leg;
      final cuffOk = c.cuff == null || gotCuff == c.cuff;
      // ignore: avoid_print
      print('${c.id}: brief(limb=$briefLimb cuff=$briefCuff) -> '
          'arm=$gotArm leg=$gotLeg cuff=$gotCuff  '
          '${armOk && legOk && cuffOk ? 'PASS' : 'FAIL'}');
      expect(armOk, isTrue,
          reason: '${c.id} armStyle 得到 "$gotArm"，期望 "${c.arm}"');
      if (c.leg != null) {
        expect(legOk, isTrue,
            reason: '${c.id} legStyle 得到 "$gotLeg"，期望 "${c.leg}"');
      }
      if (c.cuff != null) {
        expect(cuffOk, isTrue,
            reason: '${c.id} cuffStyle 得到 "$gotCuff"，期望 "${c.cuff}"');
      }
    });
  }
}
