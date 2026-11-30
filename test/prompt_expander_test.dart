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

  test('UI 模型下拉按价格低→高排序，两款性价比首选打 ⭐', () {
    final opts = expandModelOptionsForUi('siliconflow');
    expect(opts.length, greaterThan(8));
    // 严格按价格升序。
    for (var i = 1; i < opts.length; i++) {
      expect(
        opts[i - 1].priceScore,
        lessThanOrEqualTo(opts[i].priceScore),
        reason: '${opts[i - 1].model} 应排在 ${opts[i].model} 之前（价格更低）',
      );
    }
    // 最便宜档是 qwen3.8-flash / glm-5.3-flash / deepseek-flash。
    expect(opts.first.model, 'qwen3.8-flash');
    // 两款性价比首选打标，且都在列表里。
    final picks = opts.where((o) => o.valuePick).map((o) => o.model).toSet();
    expect(picks, kValuePickModels.toSet());
    for (final id in kValuePickModels) {
      expect(opts.any((o) => o.model == id), isTrue, reason: '$id 必须可选用');
    }
    // 用户点名的 DeepSeek V4.1 Flash 在列表里。
    expect(
      opts.any((o) => o.model == 'deepseek-flash'),
      isTrue,
      reason: '下拉必须能选到 DeepSeek 官方 V4.1 Flash',
    );
    // 模型 ID 不重复。
    expect(opts.map((e) => e.model).toSet().length, opts.length);
    // 跨供应商项带来源前缀，当前供应商项不带。
    final deepseek = opts.firstWhere((o) => o.model == 'deepseek-flash');
    expect(deepseek.label, contains('DeepSeek'));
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
