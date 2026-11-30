// 角色描述扩写：need 判定、端点映射、成功解析、失败降级。
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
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
    expect(sf, contains('deepseek-ai/DeepSeek-V4-Flash'));
    expect(sf, isNot(contains('deepseek-flash')), reason: '官方 deepseek-flash 属于 DeepSeek 家，不该出现在硅基下拉');
    expect(sf, isNot(contains('glm-5.3-flash')), reason: '官方 glm-5.3-flash 属于智谱家，不该出现在硅基下拉');
    expect(sf, isNot(contains('qwen3.8-flash')));
    expect(sf, isNot(contains('gpt-6.1-sol')));
    // 硅基自家最便宜的是 DeepSeek V4 Flash（价 12）。
    expect(expandModelOptionsForUi('siliconflow').first.model,
        'deepseek-ai/DeepSeek-V4-Flash');

    // DeepSeek 官方：四款自家模型，⭐ 首选在其中。
    final ds = expandModelOptionsForUi('deepseek');
    expect(
      ds.map((o) => o.model).toSet(),
      {
        'deepseek-flash',
        'deepseek-v4-pro',
        'deepseek-v4.1-reasoner',
        'deepseek-v4.1-lite',
      },
    );
    expect(ds.first.model, 'deepseek-flash');
    expect(ds.first.valuePick, isTrue);

    // 智谱：⭐ 首选 glm-5.3-flash，按价格排在第一。
    final zp = expandModelOptionsForUi('zhipu');
    expect(zp.first.model, 'glm-5.3-flash');
    expect(zp.first.valuePick, isTrue);
    expect(zp.map((o) => o.model), isNot(contains('deepseek-flash')));

    // 两款性价比首选分别落在各自的供应商下拉里。
    expect(kValuePickModels.toSet(), {'deepseek-flash', 'glm-5.3-flash'});

    // 本轮新增的模型都归属正确供应商，且没有改变各家默认推荐/排序第一项。
    final added = <String, String>{
      'deepseek-v4.1-reasoner': 'deepseek',
      'deepseek-v4.1-lite': 'deepseek',
      'Qwen/Qwen3.8-32B': 'siliconflow',
      'moonshotai/Kimi-K2.7-Thinking': 'siliconflow',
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
        'deepseek-ai/DeepSeek-V4-Flash');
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
      expect(
        (msgs.first as Map)['content'],
        contains('NEVER mention texture atlas'),
      );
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
}
