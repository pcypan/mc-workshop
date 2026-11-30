/// 配方生成器：用 mock chat 接口验证请求体、JSON 解析、异常处理。
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:mc_localizer_flutter/core/image_api.dart';
import 'package:mc_localizer_flutter/core/recipe_generator.dart';
import 'package:test/test.dart';

void main() {
  ImageApiConfig cfgFor(String provider) => ImageApiConfig(
        provider: provider,
        baseUrl: kImageApiPresets
            .firstWhere((p) => p.id == provider)
            .baseUrl,
        t2iModel: '',
        i2iModel: '',
        apiKey: 'test-key',
      );

  http.Response jsonResponse(Map<String, dynamic> body, [int status = 200]) {
    // 用 bytes 构造避免中文被 latin1 编码炸掉。
    return http.Response.bytes(
      utf8.encode(jsonEncode(body)),
      status,
      headers: {'Content-Type': 'application/json; charset=utf-8'},
    );
  }

  const recipeJson = {
    'name': '迪迦奥特曼 复合型',
    'palette': {'base': '#C8CCD4', 'accent': '#C4182C'},
    'head': {'crest': 'accent', 'eyeStyle': 'oval'},
    'body': {'emblem': 'glow'},
  };

  test('生成配方：请求体带推荐模型 + 系统提示词，返回解析后的配方', () async {
    http.Request? captured;
    final client = _MockClient((req) async {
      captured = req as http.Request;
      return jsonResponse({
        'choices': [
          {
            'message': {
              'content': jsonEncode(recipeJson),
            }
          }
        ]
      });
    });
    final recipe = await generateRecipe(
      cfgFor('siliconflow'),
      '迪迦奥特曼',
      model: 'Qwen/Qwen2.5-72B-Instruct',
      client: client,
    );
    expect(recipe.name, '迪迦奥特曼 复合型');
    expect(recipe.palette['base'], '#C8CCD4');
    expect(recipe.head.crest, 'accent');
    expect(recipe.body.emblem, 'glow');

    final body = jsonDecode(captured!.body) as Map<String, dynamic>;
    expect(body['model'], 'Qwen/Qwen2.5-72B-Instruct');
    expect((body['messages'] as List).first['role'], 'system');
    expect(captured!.url.path, endsWith('/chat/completions'));
    expect(captured!.headers['Authorization'], 'Bearer test-key');
  });

  test('通义供应商切到兼容 chat 端点', () async {
    Uri? capturedUrl;
    final client = _MockClient((req) async {
      capturedUrl = req.url;
      return jsonResponse({
        'choices': [
          {'message': {'content': jsonEncode(recipeJson)}}
        ]
      });
    });
    await generateRecipe(
      cfgFor('dashscope'),
      '孙悟空',
      model: 'qwen-max',
      client: client,
    );
    expect(
      capturedUrl.toString(),
      startsWith('https://dashscope.aliyuncs.com/compatible-mode/v1/'),
    );
  });

  test('模型输出带 markdown 围栏也能解析', () async {
    final client = _MockClient((req) async {
      return jsonResponse({
        'choices': [
          {
            'message': {
              'content': '```json\n${jsonEncode(recipeJson)}\n```',
            }
          }
        ]
      });
    });
    final recipe = await generateRecipe(
      cfgFor('zhipu'),
      '红发骑士',
      model: 'glm-4-plus',
      client: client,
    );
    expect(recipe.name, '迪迦奥特曼 复合型');
  });

  test('接口报错抛 RecipeGenException 带状态码', () async {
    final client = _MockClient((req) async {
      return jsonResponse({'error': {'message': 'quota exceeded'}}, 429);
    });
    expect(
      () => generateRecipe(
        cfgFor('openai'),
        'X',
        model: 'gpt-4o',
        client: client,
      ),
      throwsA(
        isA<RecipeGenException>().having(
          (e) => e.message,
          'message',
          contains('429'),
        ),
      ),
    );
  });

  test('返回非法 JSON 抛 RecipeGenException', () async {
    final client = _MockClient((req) async {
      return jsonResponse({
        'choices': [
          {'message': {'content': 'not a json object'}}
        ]
      });
    });
    expect(
      () => generateRecipe(
        cfgFor('siliconflow'),
        'X',
        model: 'm',
        client: client,
      ),
      throwsA(isA<RecipeGenException>()),
    );
  });

  test('未配置 Key 抛可读异常', () async {
    final cfg = ImageApiConfig(
      provider: 'siliconflow',
      baseUrl: '',
      t2iModel: '',
      i2iModel: '',
      apiKey: '',
    );
    expect(
      () => generateRecipe(cfg, 'X', model: 'm', client: _MockClient((_) async {
        return jsonResponse({});
      })),
      throwsA(isA<RecipeGenException>()),
    );
  });

  test('超人走本地标准配方：蓝衣红裤黄腰带+披风，不请求模型', () async {
    var called = false;
    final client = _MockClient((req) async {
      called = true;
      return jsonResponse({'choices': []});
    });
    final recipe = await generateRecipe(
      cfgFor('siliconflow'),
      '超人',
      model: 'ignored',
      client: client,
    );
    expect(called, isFalse);
    expect(recipe.name, '超人 Superman');
    expect(recipe.palette['base'], '#2B5FC8');
    expect(recipe.body.base, 'base');
    expect(recipe.legs.trunks, 'accent');
    expect(recipe.legs.belt, 'accent2');
    expect(recipe.cape.enabled, isTrue);
    expect(recipe.outer.hat, 'trim');
    expect(recipe.outer.hatStyle, 'hair');
  });

  test('模型输出全身同色时自动补出内层对比色', () async {
    final client = _MockClient((req) async {
      return jsonResponse({
        'choices': [
          {
            'message': {
              'content': jsonEncode({
                'name': 'Red Hero',
                'palette': {
                  'base': '#FF0000',
                  'dark': '#FF0000',
                  'light': '#FF0000',
                  'accent': '#FF0000',
                  'accent2': '#FF0000',
                },
                'head': {'base': 'base'},
                'body': {
                  'base': 'base',
                  'chest': 'none',
                  'side': 'none',
                  'inner': 'none',
                  'lower': 'none',
                },
                'arms': {
                  'base': 'base',
                  'shoulder': 'none',
                  'side': 'none',
                  'wrist': 'none',
                  'lower': 'none',
                },
                'legs': {
                  'base': 'base',
                  'center': 'none',
                  'side': 'none',
                  'boot': 'none',
                },
              })
            }
          }
        ]
      });
    });
    final recipe = await generateRecipe(
      cfgFor('siliconflow'),
      '红色英雄',
      model: 'm',
      client: client,
    );
    expect(recipe.palette['dark'], isNot('#FF0000'));
    expect(recipe.palette['accent'], isNot('#FF0000'));
    expect(recipe.body.side, 'dark');
    expect(recipe.body.lower, 'dark');
    expect(recipe.arms.lower, 'dark');
    expect(recipe.legs.center, 'accent');
    expect(recipe.legs.boot, 'dark');
  });
}

class _MockClient extends http.BaseClient {
  _MockClient(this._handler);
  final Future<http.Response> Function(http.BaseRequest req) _handler;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final resp = await _handler(request);
    return http.StreamedResponse(
      Stream<Uint8List>.value(resp.bodyBytes),
      resp.statusCode,
      headers: resp.headers,
      request: request,
    );
  }
}
