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
    expect(sf.model, 'Qwen/Qwen2.5-72B-Instruct');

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

  test('扩写模型推荐列表：每家首个为知识强的默认项，旧小模型被标记为弱', () {
    for (final provider in kExpandModelOptions.keys) {
      final opts = kExpandModelOptions[provider]!;
      expect(opts.isNotEmpty, isTrue);
      expect(defaultExpandModelFor(provider), opts.first.model);
      expect(opts.first.note, isNot(contains('不认识')));
    }
    expect(defaultExpandModelFor('siliconflow'), 'Qwen/Qwen2.5-72B-Instruct');
    expect(defaultExpandModelFor('zhipu'), 'glm-5.3');
    expect(defaultExpandModelFor('dashscope'), 'qwen4-max');
    expect(defaultExpandModelFor('openai'), 'gpt-6.1-sol');
    expect(defaultExpandModelFor('deepseek'), 'deepseek-flash');
    expect(defaultExpandModelFor('custom'), isNotEmpty);

    expect(isWeakExpandModel('Qwen/Qwen2.5-7B-Instruct'), isTrue);
    expect(isWeakExpandModel('glm-4-flash'), isTrue);
    expect(isWeakExpandModel('qwen-turbo'), isTrue);
    expect(isWeakExpandModel('gpt-4o-mini'), isTrue);
    expect(isWeakExpandModel('gpt-4o'), isTrue);
    expect(isWeakExpandModel('deepseek-chat'), isTrue);
    expect(isWeakExpandModel('deepseek-reasoner'), isTrue);
    expect(isWeakExpandModel('Qwen/Qwen2.5-72B-Instruct'), isFalse);
    expect(isWeakExpandModel('deepseek-flash'), isFalse);
  });

  test('UI 模型下拉含 DeepSeek V4.1 Flash 且跨供应商去重、当前家优先', () {
    final opts = expandModelOptionsForUi('siliconflow');
    expect(opts.length, greaterThan(10));
    // 当前供应商的推荐项排最前。
    expect(opts.first.model, 'Qwen/Qwen2.5-72B-Instruct');
    // 用户点名的 DeepSeek V4.1 Flash 在列表里。
    expect(
      opts.any((o) => o.model == 'deepseek-flash'),
      isTrue,
      reason: '下拉必须能选到 DeepSeek 官方 V4.1 Flash',
    );
    final flash = opts.firstWhere((o) => o.model == 'deepseek-flash');
    expect(flash.label, contains('DeepSeek'));
    // 模型 ID 不重复。
    expect(opts.map((e) => e.model).toSet().length, opts.length);
    // 选 DeepSeek 供应商时，官方 Flash 就是首选。
    expect(expandModelOptionsForUi('deepseek').first.model, 'deepseek-flash');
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
      expect(body['model'], 'Qwen/Qwen2.5-72B-Instruct');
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
