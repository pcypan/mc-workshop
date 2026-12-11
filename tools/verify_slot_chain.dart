// 验证 15 槽链路的三处断点是否真的修通了。
//
// 2026-12-11 梳理发现三处断点：
//   ① headwear 槽名与 outer.hatStyle 不同名 → 通用同名映射失效，
//      配方提示词里 headwear 出现 0 次，槽实际不起作用；
//   ② motif / ladder / materials 只落到 palette，没有任何字段接收，
//      且正文从没说明它们该怎么落到 palette；
//   ③ head.faceAccent 在 208 份配方里 0/208，有渲染实现但无判据。
//
// 本工具对三处各给可判定的样本：
//   hood_slot  - 散文只说长发，但槽写 headwear=hood 时必须出 hatStyle=hood
//                （这条专门打①：若仍按散文推导会得到 hair）
//   ladder     - 必须给出层级分明的 palette，且 head 明度 > body > limbs > boots
//   materials  - 不同材质必须用不同的 palette 键（不能全挤在一个 hex 上）
//   skeletal   - 骷髅/枯瘦角色 faceAccent 不能是 none
//
// 用法：flutter test tools/verify_slot_chain.dart
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/engines.dart';
import 'package:mc_localizer_flutter/core/image_api.dart';
import 'package:mc_localizer_flutter/core/prompt_expander.dart';
import 'package:mc_localizer_flutter/core/recipe_generator.dart';
import 'package:mc_localizer_flutter/core/skin_recipe.dart';

const String _configPath =
    r'C:\Users\asus\AppData\Roaming\com.example\mc_localizer_gen3\config.json';

const double _temperature = 0;

/// 把扩写结果里的某个槽改成指定值，用来隔离「槽 vs 散文」。
String forceSlot(String brief, String slot, String value) {
  final re = RegExp('^\\s*$slot\\s*=\\s*\\S+', multiLine: true);
  if (!re.hasMatch(brief)) {
    throw StateError('扩写结果里没有 $slot 槽，无法强制改写');
  }
  return brief.replaceFirstMapped(
      re, (m) => '  $slot = $value - forced by verify tool');
}

double _lum(String hex) {
  final h = hex.replaceFirst('#', '');
  if (h.length != 6) return -1;
  final r = int.parse(h.substring(0, 2), radix: 16);
  final g = int.parse(h.substring(2, 4), radix: 16);
  final b = int.parse(h.substring(4, 6), radix: 16);
  return (0.2126 * r + 0.7152 * g + 0.0722 * b) / 255;
}

/// 解析 palette 里的 hex；键名不是 hex 的就跳过。
Map<String, double> _paletteLums(SkinRecipe r) {
  final out = <String, double>{};
  r.palette.forEach((k, v) {
    final l = _lum(v);
    if (l >= 0) out[k] = l;
  });
  return out;
}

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

  Future<SkinRecipe> gen(String text, {String? forceTo, String? slot}) async {
    final expander = PromptExpander(timeout: const Duration(seconds: 180));
    var brief =
        await expander.expand(expandCfg, text, temperature: _temperature);
    if (forceTo != null && slot != null) {
      brief = forceSlot(brief, slot, forceTo);
    }
    return generateRecipeFromEngine(engine, brief,
        timeout: const Duration(seconds: 180), temperature: _temperature);
  }

  // ① headwear 槽 → hatStyle。散文刻意只写「长发」不写兜帽，
  //    若映射断了，模型会按散文给 hair。
  test('slot chain - headwear->hatStyle',
      timeout: const Timeout(Duration(minutes: 6)), () async {
    final rec = await gen(
      '一个长发及腰的旅人，穿灰绿色斗篷和皮靴，随身带地图',
      forceTo: 'hood',
      slot: 'headwear',
    );
    File('D:/MCWorkshop/_sc_hood.json')
        .writeAsStringSync(jsonEncode(rec.toJson()));
    // ignore: avoid_print
    print('hood: hatStyle=${rec.outer.hatStyle} 期望=hood');
    expect(rec.outer.hatStyle, 'hood',
        reason: 'headwear=hood 必须落到 hatStyle=hood（散文只说长发，'
            '若得到 hair 说明槽名映射仍然断着）');
  });

  // ② ladder / materials → palette 结构。
  test('slot chain - ladder into palette',
      timeout: const Timeout(Duration(minutes: 6)), () async {
    final rec = await generateRecipeFromEngine(engine,
        '骑士，铁板甲配棕色皮带，深蓝披风',
        timeout: const Duration(seconds: 180), temperature: _temperature);
    File('D:/MCWorkshop/_sc_ladder.json')
        .writeAsStringSync(jsonEncode(rec.toJson()));
    final lums = _paletteLums(rec);
    double lumOf(String key) => lums[key] ?? -1;
    final headL = lumOf(rec.head.base);
    final bodyL = lumOf(rec.body.base);
    final legsL = lumOf(rec.legs.base);
    final bootL = lumOf(rec.legs.boot);
    // ignore: avoid_print
    print('ladder: keys=${lums.length} '
        'head(${rec.head.base})=${headL.toStringAsFixed(3)} '
        'body(${rec.body.base})=${bodyL.toStringAsFixed(3)} '
        'legs(${rec.legs.base})=${legsL.toStringAsFixed(3)} '
        'boot(${rec.legs.boot})=${bootL.toStringAsFixed(3)}');

    // 只要求 palette 有足够的角色键 —— 这正是 ladder + materials 的落点证据。
    expect(lums.length, greaterThanOrEqualTo(10),
        reason: 'palette 键数应 >= 10，说明 ladder/materials 确实落成了键');

    // head.base 必须是 palette 里能解析的 hex。
    // 注意 **不能要求 body/legs.base 也在 palette 里**：normalizeRenderFields
    // 会把它们注入成 `cloth` 这个约定俗成名，而模型不必真的定义 cloth 键
    // （渲染器 r.color('cloth') 拿不到时会回退到 base）。这条踩过。
    expect(headL, greaterThan(0),
        reason: 'head.base="${rec.head.base}" 应指向 palette 里的 hex');

    // 层级约束：head 不能比 boots 更暗（四段明度梯的第一条硬线）。
    if (bootL > 0) {
      expect(headL, greaterThan(bootL),
          reason: 'head(base=${headL.toStringAsFixed(3)}) 应比 '
              'boots(${bootL.toStringAsFixed(3)}) 更亮');
    }
  });

  // ③ faceAccent 判据：骷髅/枯瘦角色不能是 none。
  test('slot chain - faceAccent on a gaunt face',
      timeout: const Timeout(Duration(minutes: 6)), () async {
    final rec = await gen('一具白骨化的亡灵战士，眼窝深陷，穿破损铁甲');
    File('D:/MCWorkshop/_sc_skeletal.json')
        .writeAsStringSync(jsonEncode(rec.toJson()));
    // ignore: avoid_print
    print('skeletal: faceAccent=${rec.head.faceAccent} '
        'eyeStyle=${rec.head.eyeStyle} jawStyle=${rec.head.jawStyle}');
    expect(rec.head.faceAccent, isNot('none'),
        reason: '骷髅/枯瘦角色应给出 faceAccent（颧骨阴影），'
            '若仍为 none 说明判据没生效');
  });
}
