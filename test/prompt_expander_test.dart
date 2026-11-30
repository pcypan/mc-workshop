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
    expect(sf.model, 'Qwen/Qwen2.5-7B-Instruct');

    final dash = PromptExpandConfig.fromImageApi(
      cfgFor('dashscope', 'https://dashscope.aliyuncs.com/api/v1'),
    );
    expect(dash.baseUrl, 'https://dashscope.aliyuncs.com/compatible-mode/v1');
    expect(dash.model, 'qwen-turbo');

    final custom = PromptExpandConfig.fromImageApi(
      cfgFor('custom', 'https://my.api/v1'),
      modelOverride: 'my-model',
    );
    expect(custom.model, 'my-model');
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
      expect(body['model'], 'Qwen/Qwen2.5-7B-Instruct');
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
