// 验证 eyeStyle 判据改写后，detailed 的产出占比是否真的提上去了。
//
// ## 为什么必须用「分布」而不是「配对」
//
// 上一轮 probe_determinism.dart 已实测：硅基流动托管的
// deepseek-ai/DeepSeek-V4.1-Flash 在 temperature=0 下同请求发 4 次仍有 2 种
// 输出，seed 更是完全不生效。所以「改前跑 1 条、改后跑 1 条、看变没变」
// 这种配对对照**无法归因** —— 单条结果的抖动和改动的效果分不开。
//
// 唯一可用的办法是看**占比**：真实皮肤（570 张）里 4 行结构眼占 54.4%，
// 改写前我们的 146 份配方里 detailed 只有 14.4%。如果改后 20 条样本里
// detailed 占比明显高于 14.4%，那就是方向性证据；如果接近 54%，那就是
// 判据真的落地了。
//
// ## 必须走完整链路
//
// eyeStyle 是**配方提示词**里的字段，不是扩写槽。所以每条样本都要
// 扩写 → 出配方 两步，直接拿散文调 generateRecipeFromEngine 会绕开扩写，
// 测出来的是「裸配方模型」的行为，不是用户真实拿到的结果。
//
// ## 样本怎么选（关键：不能全选"该用 detailed"的）
//
// 如果只用普通人/士兵这类样本，本来就该 detailed，测出来的高占比没有意义
// （那是样本选的，不是判据生效）。所以样本里有 4 条是**诱惑陷阱**：
// 冷峻的刺客、严肃的军官、神秘法师、反派 —— 这些正是旧判据会判 narrow
// 的角色。它们改后仍用 detailed，才是判据真的修正了"stern ≠ narrow"。
//
// ## 判据阈值
//
// 期望 `detailed >= 50%`。为什么不是 54%：那 54.4% 是真实皮肤的
// 「>=4 行结构」，包含了一些比 detailed 更复杂的画法（5 行里有腮红/表情
// 额外行）。我们的 detailed 恰好 4 行，所以 50% 是个合理的保守目标 ——
// 只要过半就说明它成了默认答案，而不是"偶尔想起才用"。
//
// 用法：flutter test tools/verify_eye_style_dist.dart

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

const _briefs = <String, String>{
  // —— 普通正例：本来就该 detailed ——
  'villager': '一个普通的村庄铁匠，棕色短发，穿深蓝色粗布围裙，手臂有烫伤疤痕',
  'soldier': '一位年轻的城市卫兵，短金发，穿银灰色链甲，腰佩短剑',
  'student': '一个魔法学院的女学生，黑色长发扎成马尾，白色衬衫配深绿领带',
  'catgirl': '一个猫耳少女，粉色短发，穿浅黄色连衣裙，尾巴蓬松',
  'farmer': '一位中年农夫，草帽下露出被晒红的脸，粗布工作服卷起袖子',
  'nurse': '一位医院护士，深棕色盘发，浅粉色工作服，胸前挂着工牌',
  'ranger': '一位森林巡守，深绿短发，皮甲外套配斗篷，背着一张长弓',
  'baker': '一位面包房师傅，微胖，白色围裙沾着面粉，秃顶',
  // —— 陷阱：旧判据会判 narrow 的「气质型」角色 ——
  //
  // 这四条刻意只写气质（冷酷/严肃/神秘/阴森），**不写眼睛本身的形状**。
  // 这是旧判据最容易失误的地方：把「人物性格冷」错读成「眼睛该是细缝」。
  //
  // ⚠️ assassin 曾写"目光如刀"，结果模型判 narrow —— 但那**判得对**，
  // 「目光如刀」就是字面上的刀眼，是明喻不是气质。已改掉这个措辞，
  // 否则会把「模型正确理解明喻」误判成「判据失效」。
  'assassin': '一名冷酷的暗杀者，穿黑色紧身衣，腰间挂着匕首袋，习惯独来独往',
  'officer': '一位表情严肃的帝国军官，剃得很短的灰发，深绿色军装，胸前挂满勋章',
  'mage': '一位神秘的星象法师，眼神深邃难测，紫色长袍，肩头有星图纹样',
  'villain': '一个阴森的反派术士，惨白皮肤，眼神阴冷，黑色破烂长袍',
  // —— 合法例外：应当仍然不是 detailed ——
  //
  // ⚠️ mannequin 的措辞改过一次。原来写「没有五官的白色人台模特」，
  // 模型判 visor —— 一半是措辞歧义（"白色"容易被读成白色面罩），
  // 一半是我自己的判据冲突：none 和 oval 两档都把人台当例子。
  // 现在措辞明确到「整个头部没有脸」，判据里也把 mannequin 从 oval 移除了。
  'mannequin': '一个整个头部光滑空白、没有任何面部特征的石头傀儡，不会说话',
  'mask': '一名全脸面罩的机甲驾驶员，面罩是深色单向玻璃，看不到脸',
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

  Future<SkinRecipe> gen(String text) async {
    // 超时从 180s 降到 100s：实测慢响应常撞 180s 然后重试，单条最坏要 6 分钟。
    // 扩写+配方正常 40-70s，100s 足够；超时就重试一次，比干等 3 分钟划算。
    final expander = PromptExpander(timeout: const Duration(seconds: 100));
    final brief =
        await expander.expand(expandCfg, text, temperature: _temperature);
    return generateRecipeFromEngine(engine, brief,
        timeout: const Duration(seconds: 100), temperature: _temperature);
  }

  test('eyeStyle 判据改写后 detailed 占比',
      timeout: const Timeout(Duration(minutes: 30)), () async {
    if (!ready) {
      // ignore: avoid_print
      print('SKIP: 未找到配置文件或没有 API key');
      return;
    }

    final counts = <String, int>{};
    final byName = <String, String>{};
    var n = 0;

    for (final e in _briefs.entries) {
      SkinRecipe? rec;
      // 服务端偶发慢响应，重试一次
      for (var attempt = 0; attempt < 2 && rec == null; attempt++) {
        try {
          rec = await gen(e.value);
        } catch (err) {
          if (attempt == 1) {
            // ignore: avoid_print
            print('${e.key.padRight(10)} 失败: $err');
          }
        }
      }
      if (rec == null) continue;
      final style = rec.head.eyeStyle;
      counts[style] = (counts[style] ?? 0) + 1;
      byName[e.key] = style;
      n++;
      // ignore: avoid_print
      print('${e.key.padRight(10)} eyeStyle=$style');
      // 逐条落盘，中途失败也能看到已完成的部分
      File('D:/MCWorkshop/_eye_style_dist.json')
          .writeAsStringSync(jsonEncode({'byName': byName, 'counts': counts}));
    }

    if (n == 0) {
      // ignore: avoid_print
      print('SKIP: 全部样本生成失败');
      return;
    }

    // ignore: avoid_print
    print('\n=== 汇总 n=$n ===');
    final sorted = counts.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    for (final kv in sorted) {
      // ignore: avoid_print
      print('  ${kv.key.padRight(10)} ${kv.value}  '
          '${(100 * kv.value / n).toStringAsFixed(1)}%');
    }
    final detailed = counts['detailed'] ?? 0;
    // ignore: avoid_print
    print('\ndetailed 占比 ${(100 * detailed / n).toStringAsFixed(1)}% '
        '（改前 14.4%，真实皮肤可比口径 54.4%）');

    // —— 分开统计：正例 vs 陷阱 ——
    //
    // 混合占比是个误导性数字：样本里 8/14 是「本来就该 detailed」的正例，
    // 它们把总数推高是必然的，跟判据改没改无关。真正能证明改动生效的是
    // **陷阱组**——那四条只写气质、不写眼形的角色，旧判据会判 narrow。
    const positives = {
      'villager', 'soldier', 'student', 'catgirl',
      'farmer', 'nurse', 'ranger', 'baker',
    };
    const traps = {'assassin', 'officer', 'mage', 'villain'};

    final posHit = positives.where((k) => byName[k] == 'detailed').length;
    final posN = positives.where(byName.containsKey).length;
    final trapHit = traps.where((k) => byName[k] == 'detailed').length;
    final trapN = traps.where(byName.containsKey).length;

    // ignore: avoid_print
    print('\n正例组 detailed: $posHit/$posN '
        '${posN == 0 ? '' : '(${(100 * posHit / posN).toStringAsFixed(0)}%)'}');
    // ignore: avoid_print
    print('陷阱组 detailed: $trapHit/$trapN '
        '${trapN == 0 ? '' : '(${(100 * trapHit / trapN).toStringAsFixed(0)}%)'}'
        '  ← 这才是判据是否生效的证据');

    // 硬要求 1：正例必须几乎全 detailed（这些本来就该用）。
    expect(posHit / posN, greaterThanOrEqualTo(0.85),
        reason: '正例组 detailed 覆盖不足（$posHit/$posN），'
            '说明判据没能守住"普通角色用 detailed"');

    // 硬要求 2：陷阱组至少多数要用 detailed，证明「气质冷 ≠ 细缝眼」修对了。
    //
    // 阈值定在 0.5 而不是 1.0：assassin / villain 这类真反派里，模型坚持
    // 判 narrow 有一定合理性（反派本来就是细缝眼的高频人群），强行要求
    // 全 detailed 会把"合理的少数情况"也压掉，那是矫枉过正。
    expect(trapHit / trapN, greaterThanOrEqualTo(0.5),
        reason: '陷阱组 detailed 不到一半（$trapHit/$trapN），'
            '说明"stern/cool ≠ narrow"这条判据没起作用');

    // 硬要求 2：合法例外不能被吞掉 —— 面罩必须 visor，人台必须 none。
    //
    // ⚠️ 这条最初写的是 `mannequin` 只要求 isNot('detailed')，结果它被判成
    // visor 也算"通过" —— 那是**测试太宽松造成的假通过**。人台没有脸，
    // 不是脸被遮住，判 visor 等于凭空给它加了一副面罩。现在收紧成 none。
    if (byName.containsKey('mask')) {
      expect(byName['mask'], 'visor',
          reason: '全脸面罩必须 visor，若变 detailed 说明判据把覆盖脸也当可见脸了');
    }
    if (byName.containsKey('mannequin')) {
      expect(byName['mannequin'], 'none',
          reason: '无五官人台应当 eyeStyle=none（没有脸可画），'
              '判 visor 是凭空加面罩，判 detailed 是把人台当活人');
    }
  });
}
