// 角色描述扩写：need 判定、端点映射、成功解析、失败降级。
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:mc_localizer_flutter/core/chat_completion.dart';
import 'package:mc_localizer_flutter/core/image_api.dart';
import 'package:mc_localizer_flutter/core/prompt_expander.dart';
import 'package:test/test.dart';

ImageApiConfig cfgFor(String provider, String base) => ImageApiConfig(
      provider: provider,
      baseUrl: base,
      t2iModel: '',
      i2iModel: '',
      apiKey: 'test-key',
    );

void main() {
  group('shouldExpandPrompt', () {
    test('中文角色名需要扩写', () {
      expect(shouldExpandPrompt('孙悟空'), isTrue);
      expect(shouldExpandPrompt('红发女骑士'), isTrue);
    });
    test('短英文需要扩写', () {
      expect(shouldExpandPrompt('knight'), isTrue);
      expect(shouldExpandPrompt('robot cat'), isTrue);
    });
    test('长英文描述不需要扩写', () {
      expect(
        shouldExpandPrompt('a knight in blue armor with a red cape'),
        isFalse,
      );
    });
    test('空输入不扩写', () {
      expect(shouldExpandPrompt('   '), isFalse);
    });
  });

  test('端点与模型按服务商映射', () {
    final sf = PromptExpandConfig.fromImageApi(
      cfgFor('siliconflow', 'https://api.siliconflow.cn/v1'),
    );
    expect(sf.baseUrl, 'https://api.siliconflow.cn/v1');
    expect(sf.model, 'zai-org/GLM-5.3');

    final dash = PromptExpandConfig.fromImageApi(
      cfgFor('dashscope', 'https://dashscope.aliyuncs.com/api/v1'),
    );
    expect(dash.baseUrl, 'https://dashscope.aliyuncs.com/compatible-mode/v1');
    expect(dash.model, 'qwen4-max');

    final custom = PromptExpandConfig.fromImageApi(
      cfgFor('custom', 'https://my.api/v1'),
      modelOverride: 'my-model',
    );
    expect(custom.model, 'my-model');
  });

  test('扩写模型推荐列表：只含在售适合扩写的模型，旧小模型被标记为弱', () {
    for (final provider in kExpandModelOptions.keys) {
      final opts = kExpandModelOptions[provider]!;
      expect(opts.isNotEmpty, isTrue);
      expect(defaultExpandModelFor(provider), opts.first.model);
      expect(opts.first.note, isNot(contains('不认识')));
      // 下拉里的每个模型都必须有价格字段（参与排序）。
      for (final o in opts) {
        expect(o.priceLabel, isNotEmpty, reason: '$provider/${o.model} 缺价格');
        expect(o.priceScore, lessThan(999));
      }
    }
    expect(defaultExpandModelFor('siliconflow'), 'zai-org/GLM-5.3');
    expect(defaultExpandModelFor('zhipu'), 'glm-5.3');
    expect(defaultExpandModelFor('dashscope'), 'qwen4-max');
    expect(defaultExpandModelFor('openai'), 'gpt-6.1-sol');
    expect(defaultExpandModelFor('deepseek'), 'deepseek-flash');
    expect(defaultExpandModelFor('custom'), isNotEmpty);

    // 旧默认/弃用模型不在下拉列表里。
    final allModels = kExpandModelOptions.values
        .expand((list) => list)
        .map((o) => o.model)
        .toSet();
    for (final old in [
      'Qwen/Qwen2.5-7B-Instruct',
      'glm-4-flash',
      'qwen-turbo',
      'gpt-4o-mini',
      'gpt-4o',
      'deepseek-chat',
      'deepseek-reasoner',
    ]) {
      expect(allModels.contains(old), isFalse, reason: '$old 不应出现在下拉');
    }

    // 老配置仍识别为弱模型并给出提示。
    expect(isWeakExpandModel('Qwen/Qwen2.5-7B-Instruct'), isTrue);
    expect(isWeakExpandModel('glm-4-flash'), isTrue);
    expect(isWeakExpandModel('qwen-turbo'), isTrue);
    expect(isWeakExpandModel('gpt-4o-mini'), isTrue);
    expect(isWeakExpandModel('gpt-4o'), isTrue);
    expect(isWeakExpandModel('deepseek-chat'), isTrue);
    expect(isWeakExpandModel('deepseek-reasoner'), isTrue);
    expect(isWeakExpandModel('deepseek-flash'), isFalse);
  });

  test('UI 模型下拉只列当前供应商自家模型，不混排别家', () {
    // 每家的下拉都必须严格等于该家 kExpandModelOptions 的模型集合。
    for (final provider in kExpandModelOptions.keys) {
      final opts = expandModelOptionsForUi(provider);
      final expected = kExpandModelOptions[provider]!.map((o) => o.model).toSet();
      expect(
        opts.map((o) => o.model).toSet(),
        expected,
        reason: '$provider 下拉混进了别家模型或缺了自家模型',
      );
      // 严格按价格升序。
      for (var i = 1; i < opts.length; i++) {
        expect(
          opts[i - 1].priceScore,
          lessThanOrEqualTo(opts[i].priceScore),
          reason: '${opts[i - 1].model} 应排在 ${opts[i].model} 之前（价格更低）',
        );
      }
      // 模型 ID 不重复。
      expect(opts.map((e) => e.model).toSet().length, opts.length);
    }

    // 硅基流动：只有硅基自家 4 款，没有别家模型。
    final sf = expandModelOptionsForUi('siliconflow').map((o) => o.model).toSet();
    expect(sf, contains('zai-org/GLM-5.3'));
    expect(sf, contains('deepseek-ai/DeepSeek-V4.1-Flash'));
    expect(sf, isNot(contains('deepseek-flash')), reason: '官方 deepseek-flash 属于 DeepSeek 家，不该出现在硅基下拉');
    expect(sf, isNot(contains('glm-5.3-flash')), reason: '官方 glm-5.3-flash 属于智谱家，不该出现在硅基下拉');
    expect(sf, isNot(contains('qwen3.8-flash')));
    expect(sf, isNot(contains('gpt-6.1-sol')));
    // 硅基自家最便宜的是 DeepSeek V4.1 Flash（价 12）。
    expect(expandModelOptionsForUi('siliconflow').first.model,
        'deepseek-ai/DeepSeek-V4.1-Flash');

    // DeepSeek 官方：在售只有 flash / v4-pro 两款（2026-12-15 查官方定价页确认），
    // 虚构的 v4.1-lite / v4.1-reasoner 已移除，选了必然 404。⭐ 首选在其中。
    final ds = expandModelOptionsForUi('deepseek');
    expect(
      ds.map((o) => o.model).toSet(),
      {
        'deepseek-flash',
        'deepseek-v4-pro',
      },
    );
    expect(ds.first.model, 'deepseek-flash');
    expect(ds.first.valuePick, isTrue);

    // 智谱：⭐ 首选 glm-5.3-flash，按价格排在第一。
    final zp = expandModelOptionsForUi('zhipu');
    expect(zp.first.model, 'glm-5.3-flash');
    expect(zp.first.valuePick, isTrue);
    expect(zp.map((o) => o.model), isNot(contains('deepseek-flash')));

    // 三款性价比首选分别落在各自的供应商下拉里。
    expect(
      kValuePickModels.toSet(),
      {
        'deepseek-flash',
        'glm-5.3-flash',
        'deepseek-ai/DeepSeek-V4.1-Flash',
      },
    );
    // 硅基在售 V4.1 Flash 必须出现在硅基下拉，且带 ⭐ 标记。
    final sfOpts = expandModelOptionsForUi('siliconflow');
    expect(
      sfOpts.map((o) => o.model),
      contains('deepseek-ai/DeepSeek-V4.1-Flash'),
    );
    expect(
      sfOpts
          .firstWhere((o) => o.model == 'deepseek-ai/DeepSeek-V4.1-Flash')
          .valuePick,
      isTrue,
    );
    // 旧版 V4 Flash ID 已下架，不应再出现在下拉里误导用户。
    expect(
      sfOpts.map((o) => o.model),
      isNot(contains('deepseek-ai/DeepSeek-V4-Flash')),
    );

    // 本轮新增的模型都归属正确供应商，且没有改变各家默认推荐/排序第一项。
    // 注：deepseek-v4.1-lite/reasoner、Qwen3.8-32B、Kimi-K2.7-Thinking 经
    // 官方 /v1/models 与定价页核实均已下架/不存在，已从清单移除，不再断言。
    final added = <String, String>{
      'glm-5.3-air': 'zhipu',
      'glm-4.7-flash': 'zhipu',
      'qwen3.8-plus': 'dashscope',
      'qwen3.7-flash': 'dashscope',
      'gpt-6.1-mini': 'openai',
      'gpt-5.6-pro': 'openai',
    };
    for (final entry in added.entries) {
      expect(providerForExpandModel(entry.key), entry.value,
          reason: '${entry.key} 应归属 ${entry.value}');
      expect(
        expandModelOptionsForUi(entry.value).map((o) => o.model),
        contains(entry.key),
      );
    }
    expect(defaultExpandModelFor('siliconflow'), 'zai-org/GLM-5.3');
    expect(expandModelOptionsForUi('siliconflow').first.model,
        'deepseek-ai/DeepSeek-V4.1-Flash');
    expect(expandModelOptionsForUi('deepseek').first.model, 'deepseek-flash');
    expect(expandModelOptionsForUi('zhipu').first.model, 'glm-5.3-flash');
  });

  test('老配置跨供应商模型能反查到所属供应商', () {
    expect(providerForExpandModel('deepseek-flash'), 'deepseek');
    expect(providerForExpandModel('glm-5.3-flash'), 'zhipu');
    expect(providerForExpandModel('zai-org/GLM-5.3'), 'siliconflow');
    expect(providerForExpandModel('my-custom-model'), isNull);
    expect(providerForExpandModel('  '), isNull);
  });

  test('供应商预设含 DeepSeek 官方，且排在推荐硅基之后', () {
    final ids = kImageApiPresets.map((p) => p.id).toList();
    expect(ids, contains('deepseek'));
    expect(ids.first, 'siliconflow', reason: '第一项仍是默认推荐硅基，保证生图默认模型不变');
    final ds = imagePresetById('deepseek')!;
    expect(ds.baseUrl, 'https://api.deepseek.com');
    expect(ds.t2iModel, isEmpty, reason: 'DeepSeek 不提供生图模型');
  });

  test('知名角色识别规则写入系统提示词', () {
    expect(
      kPromptExpandSystem,
      contains('迪迦奥特曼'),
    );
    expect(
      kPromptExpandSystem,
      contains('signature colors'),
    );
    expect(
      kPromptExpandSystem,
      contains('never replace it with a generic armored hero'),
    );
    // 知名角色只作识别示例，不能把写死色号套到原创角色上。
    expect(kPromptExpandSystem, contains('NEVER borrow colors or marks'));
    for (final baked in const [
      'silver, crimson red and royal purple',
      '#C4182C',
      '#C8CCD4',
    ]) {
      expect(
        kPromptExpandSystem,
        isNot(contains(baked)),
        reason: '$baked 不应写死在扩写提示词里',
      );
    }
  });

  test('成功扩写：解析 choices[0].message.content 并去引号', () {
    var capturedBody = '';
    final client = MockClient((req) async {
      capturedBody = req.body;
      return http.Response(
        jsonEncode({
          'choices': [
            {'message': {'content': '"Sun Wukong, golden monkey king, red cape"'}}
          ]
        }),
        200,
      );
    });
    final expander = PromptExpander(client: client);
    final out = expander.expand(
      PromptExpandConfig.fromImageApi(
        cfgFor('siliconflow', 'https://api.siliconflow.cn/v1'),
      ),
      '孙悟空',
      slim: true,
    );
    expect(out, completes);
    out.then((text) {
      expect(text, 'Sun Wukong, golden monkey king, red cape');
      final body = jsonDecode(capturedBody) as Map<String, dynamic>;
      expect(body['model'], 'zai-org/GLM-5.3');
      final msgs = body['messages'] as List;
      expect((msgs.first as Map)['role'], 'system');
      expect((msgs.last as Map)['content'], contains('slim (Alex) model'));
      // v2 起扩写要同时产出渲染决策槽，不再禁止提及结构术语——
      // 旧版那句「NEVER mention texture atlas」正是让模型无从选择
      // detailed 眼睛 / garmentStyle 等字段的原因。
      final sys = (msgs.first as Map)['content'] as String;
      expect(sys, contains('RENDER DECISIONS'));
      // 2026-12-13：eyeStyle 从 5 档扩到 8 档，并按真人实测分布给配额，
      // lidded（两行日常眼）成为最高档。断言改成校验槽名清单的前两位。
      expect(sys, contains('eyeStyle = lidded|detailed'));
      expect(sys, contains('garmentStyle = auto|panel|full|outline|open|sleeve'));
      // v13：limbStyle 是唯一能表达「露前臂/短裤」的槽。208 份配方里
      // armStyle/legStyle 100% 缺失，四肢恒为实心柱子，3D 下没有层次。
      expect(sys, contains('limbStyle = auto|short|full|sleeve'));
      expect(sys, contains('outer.armStyle and outer.legStyle'));
      expect(sys, contains('twenty-two fixed slots'));
      // v15：garmentDetail 决定躯干正面有没有纽扣/拉链/口袋这类小件。
      // 100 条配方零使用（字段刚加），brief 里必须有一行强制模型做决策。
      expect(sys, contains('garmentDetail = none|buttons|zipper|pocket|stitch|patch'));
      expect(sys, contains('A BELT IS NOT THIS FIELD'));
      // v14：headwear 决定整个顶部剪影（208 份里四值全用，却一直没有槽引导）；
      // cuffStyle 在 196 份配方里 100% 缺失，和 armStyle 同级的真缺口。
      expect(sys, contains('headwear = hair|cap|hood|helmet'));
      expect(sys, contains('outer.hatStyle'));
      expect(sys, contains('cuffStyle = none|band|frill'));
      expect(sys, contains('outer.cuffStyle'));
      expect(sys, contains('colorLimit = 12-24'));
      // 区间须与实测取值一致：208 个配方实取 12–22，旧枚举 16|20|22|24
      // 与配方侧「4–24」自相矛盾，模型才自己跑去写 12/14/15/17/18。
      expect(sys, isNot(contains('colorLimit = 16|20|22|24')));
      expect(sys, isNot(contains('NEVER mention texture atlas')));
    });
  });

  test('接口报错抛 PromptExpandException（调用方据此降级）', () {
    final client = MockClient((req) async {
      return http.Response(
        jsonEncode({'error': {'message': 'no text permission'}}),
        403,
      );
    });
    final expander = PromptExpander(client: client);
    expect(
      expander.expand(
        PromptExpandConfig.fromImageApi(
          cfgFor('siliconflow', 'https://api.siliconflow.cn/v1'),
        ),
        '孙悟空',
      ),
      throwsA(isA<PromptExpandException>()),
    );
  });

  test('重复输出的决策槽只保留第一组，避免尾部被截断', () {
    // 真实 API 实测：3 个角色里 1 个把 12 槽整块连写两遍，
    // 第二遍把文本撑长、colorLimit 之后的槽位被截断。
    const first = 'PART 1 - APPERANCE: Red hair, dark red tunic.\n\n'
        'PART 2 - RENDER DECISIONS:\n'
        'motif = knight - silhouette\n'
        'rampSteps = 6 - cloth\n'
        'edgeLight = false - body is not near white\n'
        'eyeStyle = detailed - visible face\n'
        'headwear = helmet - covered head\n'
        'garmentStyle = full - tight suit\n'
        'limbStyle = short - bare forearms\n'
        'cuffStyle = band - solid cuff\n'
        'hemCut = split - long coat vent\n'
        'colorLimit = 22 - normal\n'
        'ladder = red>black>brown>gold\n'
        'materials = cloth, leather, metal\n'
        'seams = chest:gold, side:gold\n'
        'face = brow:high, mouth:smile\n'
        'pattern = none - no print';
    final duplicated = '$first\n'
        'motif = knight - silhouette\n'
        'rampSteps = 6 - cloth\n'
        'colorLimit = 22 - normal\n';

    final cleaned = dedupeDecisionSlots(duplicated);
    expect(cleaned, first);
    expect(cleaned.split('\n').where((l) => l.startsWith('motif')).length, 1);
    expect(cleaned, contains('colorLimit = 22'));

    // 没有重复时要原样返回，不能误伤。
    expect(dedupeDecisionSlots(first), first);
    // 纯自然语言描述（旧格式）也不受影响。
    const prose = 'Sun Wukong, golden monkey king, red cape.';
    expect(dedupeDecisionSlots(prose), prose);
  });

  test('limbStyle 参与去重：重复出现时必须连同其后槽位一起截断', () {
    // dedupeDecisionSlots 判定重复后用 break（不是 continue），后面全部丢弃。
    // 如果槽名清单漏了 limbStyle，它重复出现就不会被识别，第二组会原样留下，
    // 文本变长 → 尾部槽位被 max_tokens 切掉 → 配方模型静默漏填 colorLimit。
    const head = 'PART 1: Red hoodie.\n'
        'motif = hooded - silhouette\n'
        'rampSteps = 6 - cloth\n'
        'edgeLight = true - not near white\n'
        'eyeStyle = detailed - visible\n'
        'garmentStyle = panel - solid\n';
    const limb = 'limbStyle = short - bare forearms\n';
    const tailPart = 'hemCut = none - clean\n'
        'colorLimit = 20 - normal\n'
        'pattern = none - no print';

    // 正常无重复：limbStyle 原样保留，后面的槽也在。
    final normal = '$head$limb$tailPart';
    expect(dedupeDecisionSlots(normal), normal);

    // 从 limbStyle 开始重复整块：第二组必须被丢掉。
    final dup = '$head$limb$tailPart\n$limb$tailPart';
    final cleaned = dedupeDecisionSlots(dup);
    expect(cleaned, normal, reason: 'limbStyle 重复块未被截断');
    expect(cleaned.split('\n').where((l) => l.startsWith('limbStyle')).length, 1);
  });

  group('设置页预设 → 皮肤生成模型映射与强度提示', () {
    test('预设 id 映射到扩写表 provider，命名差异集中处理', () {
      expect(expandProviderForPreset('glm'), 'zhipu');
      expect(expandProviderForPreset('qwen'), 'dashscope');
      expect(expandProviderForPreset('deepseek'), 'deepseek');
      expect(expandProviderForPreset('siliconflow'), 'siliconflow');
      expect(expandProviderForPreset('openai'), 'openai');
      // 没有扩写选项的供应商原样返回，由兜底选项接住，不崩。
      expect(expandProviderForPreset('kimi'), 'kimi');
    });

    test('弱模型判为 weak，强模型判为 strong', () {
      expect(strengthOfExpandModel('Qwen/Qwen2.5-7B-Instruct'),
          ExpandStrength.weak);
      expect(strengthOfExpandModel('glm-4-flash'), ExpandStrength.weak);
      expect(strengthOfExpandModel('deepseek-ai/DeepSeek-V4.1-Flash'),
          ExpandStrength.strong);
      expect(strengthOfExpandModel('deepseek-flash'), ExpandStrength.strong);
      expect(strengthOfExpandModel('zai-org/GLM-5.3'), ExpandStrength.strong);
    });

    test('强度提示文案对弱模型明确建议换强模型', () {
      expect(expandStrengthHint(ExpandStrength.weak), contains('强模型'));
      expect(expandStrengthHint(ExpandStrength.strong), contains('配色更稳'));
    });

    test('各供应商的默认推荐项都判为强模型，不落入未分类', () {
      for (final provider in kExpandModelOptions.keys) {
        final recommended = defaultExpandModelFor(provider);
        expect(strengthOfExpandModel(recommended), ExpandStrength.strong,
            reason: '$provider 推荐项 $recommended 应是强模型');
      }
    });
  });

  group('clampExpandedText 保尾截断', () {
    const slots = 'motif = a hooded silhouette - carried by hat\n'
        'rampSteps = 6 - cloth\n'
        'edgeLight = true - not near white\n'
        'eyeStyle = detailed - visible face\n'
        'headwear = hood - cloth hood\n'
        'hair = bob, black - chin length\n'
        'mark = scar over left cheek - battle worn\n'
        'garmentStyle = panel - solid garment\n'
        'limbStyle = sleeve - long sleeve\n'
        'cuffStyle = band - solid cuff\n'
        'hemCut = none - clean hem\n'
        'colorLimit = 22 - normal\n'
        'ladder = head>body>limbs>boots - as planned\n'
        'materials = steel, leather - two materials\n'
        'seams = chest, side, belt, boot, wrist, shoulder - six filled\n'
        'face = brow/mouth drawn - visible\n'
        'pattern = none - no print named';

    test('v13 的 hair/mark 两槽也在保尾范围内', () {
      // 这两个槽是 2026-12-13 加的，必须同时进 clampExpandedText 的槽位正则
      // 和 dedupeDecisionSlots 的白名单——否则重复块检测与保尾截断都看不见
      // 它们，模型写了也会被当成 Part 1 的一部分压掉。
      final long = List.filled(600, 'word').join(' ');
      final out = clampExpandedText('$long\n$slots', 4000);
      for (final k in ['hair =', 'mark =', 'pattern =']) {
        expect(out.contains(k), isTrue, reason: '缺少槽位 $k');
      }
      expect(dedupeDecisionSlots(slots), slots);
    });

    test('未超长时原样返回', () {
      const t = 'short appearance\n$slots';
      expect(clampExpandedText(t, 4000), t);
    });

    test('实际调用上限是 4000，且能容下一个饱满的 Part 1', () {
      // 3600 时代槽块常年占 3200+，Part 1 只剩 375 余量，描述被压得极薄。
      // 这一条钉住「上限足够装下 ~1100 字符的描述 + 完整十二槽」。
      // 若以后有人改回小值，这里会直接失败。
      final head = List.filled(180, 'word').join(' '); // ≈ 900 字符
      final t = '$head\n$slots';
      expect(t.length, lessThan(4000), reason: '样例本身不该超长');
      expect(clampExpandedText(t, 4000), t);

      // 明显超长的文本仍然只压 Part 1、保全部槽位。
      final long = List.filled(600, 'word').join(' ');
      final out = clampExpandedText('$long\n$slots', 4000);
      expect(out.length, lessThanOrEqualTo(4000));
      for (final k in ['motif =', 'face =', 'pattern =']) {
        expect(out.contains(k), isTrue, reason: '缺少槽位 $k');
      }
    });

    test('超长时保住全部十五槽，只压 Part 1', () {
      final head = List.filled(400, 'word').join(' ');
      final t = '$head\n$slots';
      expect(t.length, greaterThan(2200));
      final out = clampExpandedText(t, 2200);
      expect(out.length, lessThanOrEqualTo(2200));
      // 十五个槽位一个都不能少 —— 这是本函数的唯一目的
      for (final k in [
        'motif =', 'rampSteps =', 'edgeLight =', 'eyeStyle =', 'headwear =',
        'garmentStyle =', 'limbStyle =', 'cuffStyle =', 'hemCut =',
        'colorLimit =', 'ladder =', 'materials =', 'seams =', 'face =',
        'pattern =',
      ]) {
        expect(out.contains(k), isTrue, reason: '缺少槽位 $k');
      }
      // Part 1 被压短了
      expect(out.length, lessThan(t.length));
    });

    test('槽位块自身超长时才丢尾部', () {
      final t = slots;
      final out = clampExpandedText(t, 100);
      expect(out.length, lessThanOrEqualTo(100));
      expect(out.startsWith('motif ='), isTrue);
    });

    test('识别不出槽位块时按词边界截断，不留半截单词', () {
      final t = List.filled(200, 'lorem').join(' ');
      final out = clampExpandedText(t, 50);
      expect(out.length, lessThanOrEqualTo(50));
      // 每个词都必须是完整的 'lorem'，不能出现 'lor' / 'lore' 这类残词。
      expect(out.trim().split(RegExp(r'\s+')).every((w) => w == 'lorem'), isTrue,
          reason: '截断后出现了半个单词：${out.trim().split(RegExp(r'\s+')).last}');
    });
  });

  group('截断与思考模型防护', () {
    http.Response chatResp(
      String content, {
      String finish = 'stop',
      String? reasoning,
    }) {
      return http.Response.bytes(
        utf8.encode(jsonEncode({
          'choices': [
            {
              'finish_reason': finish,
              'message': {
                'content': content,
                'reasoning_content': ?reasoning,
              },
            }
          ]
        })),
        200,
        // 故意不带 charset：真实 OpenAI 兼容接口常只回 application/json，
        // 必须按 UTF-8 解码字节，否则中文会乱码。
        headers: {'Content-Type': 'application/json'},
      );
    }

    test('提示词槽位数量文案一致：twenty-two，不再写 eighteen', () {
      expect(kPromptExpandSystem, contains('twenty-two fixed slots'));
      expect(kPromptExpandSystem, contains('twenty-two slots EXACTLY ONCE'));
      expect(kPromptExpandSystem, isNot(contains('eighteen slots')));
    });

    test('关闭思考参数按供应商发送：智谱/硅基带 thinking，OpenAI 非推理型号不带', () async {
      final captured = <Map<String, dynamic>>[];
      final client = MockClient((req) async {
        captured.add(jsonDecode(req.body) as Map<String, dynamic>);
        return chatResp('Sun Wukong, golden fur.');
      });
      final expander = PromptExpander(client: client);
      await expander.expand(
        PromptExpandConfig.fromImageApi(
          cfgFor('zhipu', 'https://open.bigmodel.cn/api/paas/v4'),
          modelOverride: 'glm-4.7-flash',
        ),
        '孙悟空',
      );
      await expander.expand(
        PromptExpandConfig.fromImageApi(
          cfgFor('siliconflow', 'https://api.siliconflow.cn/v1'),
          modelOverride: 'zai-org/GLM-5.3',
        ),
        '孙悟空',
      );
      await expander.expand(
        PromptExpandConfig.fromImageApi(
          cfgFor('openai', 'https://api.openai.com/v1'),
          modelOverride: 'gpt-4o-mini',
        ),
        '孙悟空',
      );
      expect(captured[0]['thinking'], {'type': 'disabled'});
      expect(captured[0]['max_tokens'], 2048);
      expect(captured[1]['thinking'], {'type': 'disabled'});
      expect(captured[2].containsKey('thinking'), isFalse);
      expect(captured[2].containsKey('reasoning_effort'), isFalse);
    });

    test('思考参数被接口 400 拒绝时自动去掉重试并成功', () async {
      resetThinkingParamRejectionCache();
      addTearDown(resetThinkingParamRejectionCache);
      final bodies = <Map<String, dynamic>>[];
      final client = MockClient((req) async {
        final body = jsonDecode(req.body) as Map<String, dynamic>;
        bodies.add(body);
        if (body.containsKey('thinking')) {
          return http.Response(
            jsonEncode({
              'error': {'message': 'Unknown parameter: thinking'},
            }),
            400,
            headers: {'Content-Type': 'application/json'},
          );
        }
        return chatResp('Sun Wukong, golden fur.');
      });
      final expander = PromptExpander(client: client);
      final out = await expander.expand(
        PromptExpandConfig.fromImageApi(
          cfgFor('custom', 'https://strict.example/v1'),
          modelOverride: 'strict-model',
        ),
        '孙悟空',
      );
      expect(out, contains('Sun Wukong'));
      expect(bodies.length, 2);
      expect(bodies[0]['thinking'], {'type': 'disabled'});
      expect(bodies[1].containsKey('thinking'), isFalse);
      // 第二次请求走缓存，直接不带 thinking，只发一次。
      await expander.expand(
        PromptExpandConfig.fromImageApi(
          cfgFor('custom', 'https://strict.example/v1'),
          modelOverride: 'strict-model',
        ),
        '孙悟空',
      );
      expect(bodies.length, 3);
      expect(bodies[2].containsKey('thinking'), isFalse);
    });

    test('智谱 glm-5 系列始终思考，改发 reasoning_effort=low 而不是 disabled', () async {
      // 实测 glm-5.3 / glm-5.3-flash 传 disabled 会 HTTP 400 / code 1210：
      // 「该模型始终思考，不支持关闭思考」。官方文档要求改发 reasoning_effort
      // 低档；实测 low 把「只回复 OK」的思考 token 从 75 压到 10。
      final captured = <Map<String, dynamic>>[];
      final client = MockClient((req) async {
        captured.add(jsonDecode(req.body) as Map<String, dynamic>);
        return chatResp('Sun Wukong, golden fur.');
      });
      final expander = PromptExpander(client: client);
      for (final model in ['glm-5.3', 'glm-5.3-flash']) {
        await expander.expand(
          PromptExpandConfig.fromImageApi(
            cfgFor('zhipu', 'https://open.bigmodel.cn/api/paas/v4'),
            modelOverride: model,
          ),
          '孙悟空',
        );
      }
      for (final body in captured) {
        expect(body.containsKey('thinking'), isFalse);
        expect(body['reasoning_effort'], 'low');
      }
    });

    test('finish_reason=length 时翻倍 max_tokens 重试一次并成功', () async {
      final sizes = <int>[];
      final client = MockClient((req) async {
        final body = jsonDecode(req.body) as Map<String, dynamic>;
        sizes.add(body['max_tokens'] as int);
        if (sizes.length == 1) {
          return chatResp('PART 1 ... tail cut', finish: 'length');
        }
        return chatResp('PART 1 complete.\nmotif = hero - ok');
      });
      final expander = PromptExpander(client: client);
      final text = await expander.expand(
        PromptExpandConfig.fromImageApi(
          cfgFor('siliconflow', 'https://api.siliconflow.cn/v1'),
        ),
        '孙悟空',
      );
      expect(sizes, [2048, 4096]);
      expect(text, contains('motif = hero'));
    });

    test('持续截断时抛出明确的截断异常而不是内容为空', () async {
      final client = MockClient(
        (req) async => chatResp('PART 1 only', finish: 'length'),
      );
      final expander = PromptExpander(client: client);
      await expectLater(
        expander.expand(
          PromptExpandConfig.fromImageApi(
            cfgFor('siliconflow', 'https://api.siliconflow.cn/v1'),
          ),
          '孙悟空',
        ),
        throwsA(predicate(
          (e) => e is PromptExpandException && e.message.contains('截断'),
        )),
      );
    });

    test('只有 reasoning_content、content 为空时也会重试并成功', () async {
      var calls = 0;
      final client = MockClient((req) async {
        calls++;
        if (calls == 1) {
          return chatResp('', finish: 'length', reasoning: 'thinking...');
        }
        return chatResp('PART 1 complete.');
      });
      final expander = PromptExpander(client: client);
      final text = await expander.expand(
        PromptExpandConfig.fromImageApi(
          cfgFor('siliconflow', 'https://api.siliconflow.cn/v1'),
        ),
        '孙悟空',
      );
      expect(calls, 2);
      expect(text, 'PART 1 complete.');
    });

    test('响应头不带 charset 时中文仍按 UTF-8 正确解码', () async {
      final client = MockClient(
        (req) async => chatResp('PART 1: 银色铠甲骑士'),
      );
      final expander = PromptExpander(client: client);
      final text = await expander.expand(
        PromptExpandConfig.fromImageApi(
          cfgFor('openai', 'https://api.openai.com/v1'),
        ),
        '骑士',
      );
      expect(text, contains('银色铠甲骑士'));
    });
  });
}
