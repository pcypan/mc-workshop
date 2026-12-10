// 图像生成 API：多供应商请求体构造、响应解析（URL/base64）、图生图、异常。
import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:mc_localizer_flutter/core/image_api.dart';
import 'package:test/test.dart';

/// 最小合法 1×1 PNG（0x89 PNG 头 + IHDR），够服务层做格式校验。
final String _tinyPngBase64 =
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8DwHwAFAAH/q842iQAAAABJRU5ErkJggg==';

Uint8List get _tinyPng => base64Decode(_tinyPngBase64);

ImageApiConfig _cfg(String provider) {
  final p = imagePresetById(provider)!;
  return ImageApiConfig(
    provider: p.id,
    baseUrl: p.baseUrl,
    t2iModel: p.t2iModel,
    i2iModel: p.i2iModel,
    apiKey: 'sk-test',
  );
}

void main() {
  t2iModelOptionTests();
  group('ImageApiConfig', () {
    test('预设填充 base/模型，applyPreset 保留 Key', () {
      final c = ImageApiConfig(
        provider: 'custom',
        baseUrl: '',
        t2iModel: '',
        i2iModel: '',
        apiKey: 'my-key',
      ).applyPreset('siliconflow');
      expect(c.baseUrl, 'https://api.siliconflow.cn/v1');
      expect(c.t2iModel, 'Kwai-Kolors/Kolors');
      expect(c.apiKey, 'my-key');
    });

    test('toJson/fromJson 往返保留配置，Key 单独注入', () {
      final c = _cfg('zhipu');
      final json = c.toJson();
      final back = ImageApiConfig.fromJson(json, 'injected-key');
      expect(back.provider, 'zhipu');
      expect(back.t2iModel, 'cogview-3-flash');
      expect(back.apiKey, 'injected-key');
    });

    test('configured 要求 Key 与地址都非空', () {
      expect(_cfg('openai').configured, isTrue);
      expect(
        ImageApiConfig(
          provider: 'openai',
          baseUrl: 'https://api.openai.com/v1',
          t2iModel: 'gpt-image-1',
          i2iModel: 'gpt-image-1',
          apiKey: '',
        ).configured,
        isFalse,
      );
    });
  });

  group('文生图响应解析', () {
    test('硅基流动：images[0].url → 下载得到 PNG', () async {
      http.BaseRequest? genReq;
      final client2 = MockClient((req) async {
        if (req.method == 'POST') {
          genReq = req;
          return http.Response(
            jsonEncode({'images': [{'url': 'https://img.test/a.png'}]}),
            200,
          );
        }
        return http.Response.bytes(_tinyPng, 200);
      });
      final result = await ImageApiClient(client: client2)
          .textToImage(_cfg('siliconflow'), 'a knight');
      expect(result.length, greaterThan(20));
      expect(result[0], 0x89);
      final sent = jsonDecode(utf8.decode((genReq! as http.Request).bodyBytes)) as Map;
      expect(sent['model'], 'Kwai-Kolors/Kolors');
      expect(sent['prompt'], 'a knight');
      expect(sent['image_size'], '1024x1024');
      client2.close();
    });

    test('智谱：data[0].url → 下载得到 PNG', () async {
      http.BaseRequest? genReq;
      final client = MockClient((req) async {
        if (req.method == 'POST') {
          genReq = req;
          return http.Response(
            jsonEncode({'data': [{'url': 'https://img.test/z.png'}]}),
            200,
          );
        }
        return http.Response.bytes(_tinyPng, 200);
      });
      final result =
          await ImageApiClient(client: client).textToImage(_cfg('zhipu'), '猫');
      expect(result[1], 0x50);
      final sent = jsonDecode(utf8.decode((genReq! as http.Request).bodyBytes)) as Map;
      expect(sent['model'], 'cogview-3-flash');
      expect(sent['size'], '1024x1024');
      client.close();
    });

    test('OpenAI：data[0].b64_json 直接解码，无需二次下载', () async {
      var calls = 0;
      final client = MockClient((req) async {
        calls++;
        return http.Response(
          jsonEncode({'data': [{'b64_json': _tinyPngBase64}]}),
          200,
        );
      });
      final result = await ImageApiClient(client: client)
          .textToImage(_cfg('openai'), 'astronaut');
      expect(result[0], 0x89);
      expect(calls, 1);
      client.close();
    });
  });

  group('图生图', () {
    test('硅基流动：请求体带 image base64 data URI，用编辑模型', () async {
      http.BaseRequest? genReq;
      final client = MockClient((req) async {
        if (req.method == 'POST') {
          genReq = req;
          return http.Response(
            jsonEncode({'images': [{'url': 'https://img.test/e.png'}]}),
            200,
          );
        }
        return http.Response.bytes(_tinyPng, 200);
      });
      final result = await ImageApiClient(client: client).imageToImage(
        _cfg('siliconflow'),
        'change to knight',
        _tinyPng,
      );
      expect(result.length, greaterThan(20));
      final sent = jsonDecode(utf8.decode((genReq! as http.Request).bodyBytes)) as Map;
      expect(sent['model'], 'Qwen/Qwen-Image-Edit-2509');
      expect(sent['image'], startsWith('data:image/png;base64,'));
      client.close();
    });

    test('智谱图生图：明确报错提示切换供应商', () async {
      final client = MockClient((req) async => http.Response('{}', 200));
      expect(
        () => ImageApiClient(client: client).imageToImage(
          _cfg('zhipu'),
          'x',
          _tinyPng,
        ),
        throwsA(
          isA<ImageApiException>().having(
            (e) => e.message,
            'message',
            allOf(
              contains('不支持图生图'),
              // 措辞必须给出**可执行的下一步**，否则用户会误判成 Key 问题。
              contains('硅基流动'),
              contains('Qwen/Qwen-Image-Edit'),
            ),
          ),
        ),
      );
      client.close();
    });
  });

  group('异常处理', () {
    test('未配置 Key 抛用户可读异常', () async {
      final client = MockClient((req) async => http.Response('{}', 200));
      final cfg = _cfg('openai').copyWith(apiKey: '');
      expect(
        () => ImageApiClient(client: client).textToImage(cfg, 'x'),
        throwsA(
          isA<ImageApiException>().having(
            (e) => e.message,
            'message',
            contains('未配置'),
          ),
        ),
      );
      client.close();
    });

    test('接口 error 字段转成可读消息', () async {
      final client = MockClient((req) async => http.Response(
            jsonEncode({'error': {'message': 'invalid api key'}}),
            401,
          ));
      expect(
        () => ImageApiClient(client: client).textToImage(_cfg('openai'), 'x'),
        throwsA(
          isA<ImageApiException>().having(
            (e) => e.message,
            'message',
            contains('invalid api key'),
          ),
        ),
      );
      client.close();
    });

    test('HTTP 500 抛带状态码的异常', () async {
      final client = MockClient((req) async => http.Response('boom', 500));
      expect(
        () => ImageApiClient(client: client).textToImage(_cfg('openai'), 'x'),
        throwsA(
          isA<ImageApiException>().having(
            (e) => e.message,
            'message',
            contains('500'),
          ),
        ),
      );
      client.close();
    });
  });

  group('错误归因（diagnoseApiError）', () {
    test('中文鉴权报文 → 指向 Key 归属，保留原文', () {
      final s = diagnoseApiError('令牌已过期或验证不正确');
      expect(s, contains('令牌已过期或验证不正确'), reason: '原始报文不能丢');
      expect(s, contains('鉴权失败'));
      expect(s, contains('当前所选供应商'), reason: '要说明 Key 必须同源');
    });

    test('英文 invalid api key → 同样归为鉴权', () {
      final s = diagnoseApiError(
        'Authentication Fails, Your api key: ****gsmc is invalid',
      );
      expect(s, contains('鉴权失败'));
    });

    test('模型不存在 → 指向「模型名与供应商不匹配」而不是 Key 问题', () {
      final s = diagnoseApiError('model Qwen/Qwen-Image-Edit-2509 not found');
      expect(s, contains('模型不可用'));
      expect(s, contains('硅基流动'));
      // 关键：不能误导用户去改 Key
      expect(s.contains('鉴权失败'), isFalse);
    });

    test('余额不足与限流分别归因', () {
      expect(diagnoseApiError('insufficient balance'), contains('余额不足'));
      expect(diagnoseApiError('rate limit exceeded'), contains('限流'));
    });

    test('无法识别的报文原样返回，不瞎猜', () {
      const raw = 'some totally unknown failure xyz';
      expect(diagnoseApiError(raw), raw);
    });

    test('HTTP 401 的最终消息带 actionable hint', () async {
      final client = MockClient((req) async => http.Response(
            jsonEncode({'error': {'message': 'invalid api key'}}),
            401,
          ));
      expect(
        () => ImageApiClient(client: client).textToImage(_cfg('openai'), 'x'),
        throwsA(
          isA<ImageApiException>().having(
            (e) => e.message,
            'message',
            allOf(contains('401'), contains('鉴权失败')),
          ),
        ),
      );
      client.close();
    });
  });
}

/// 生图模型推荐列表：每家都有推荐项，默认与供应商预设一致，未知供应商有兜底。
void t2iModelOptionTests() {
  group('生图模型推荐', () {
    for (final provider in ['siliconflow', 'zhipu', 'dashscope', 'openai']) {
      test('$provider 有非空推荐列表且默认项为真实模型', () {
        final opts = kT2iModelOptions[provider]!;
        expect(opts, isNotEmpty);
        expect(opts.first.model, isNotEmpty);
        expect(defaultT2iModelFor(provider), opts.first.model);
      });
    }
    test('默认推荐与供应商预设保持一致（无生图能力的供应商除外）', () {
      for (final preset in kImageApiPresets) {
        if (preset.t2iModel.isEmpty) {
          // DeepSeek 只提供文本模型，生图回退到硅基 Kolors，不要求预设一致。
          expect(preset.id, 'deepseek');
          expect(defaultT2iModelFor(preset.id), isNotEmpty);
          continue;
        }
        expect(defaultT2iModelFor(preset.id), preset.t2iModel);
      }
    });
    test('未知供应商回退到硅基 Kolors', () {
      expect(defaultT2iModelFor('custom'), 'Kwai-Kolors/Kolors');
    });
    test('新增生图型号落在自家供应商且默认推荐不变', () {
      final added = <String, List<String>>{
        'siliconflow': [
          'black-forest-labs/FLUX.1-dev',
          'Kwai-Kolors/Kolors-Vdag',
        ],
        'zhipu': ['cogview-4-flash'],
        'dashscope': ['wanx3.0-t2i-turbo'],
        'openai': ['gpt-image-1-mini'],
      };
      for (final entry in added.entries) {
        final ids = kT2iModelOptions[entry.key]!.map((o) => o.model).toList();
        for (final id in entry.value) {
          expect(ids, contains(id), reason: '$entry.key 下拉缺少 $id');
        }
        // 新增项追加在末尾，第一项仍是原来的默认推荐。
        expect(ids.first, kT2iModelOptions[entry.key]!.first.model);
      }
      expect(defaultT2iModelFor('siliconflow'), 'Kwai-Kolors/Kolors');
      expect(defaultT2iModelFor('zhipu'), 'cogview-3-flash');
      expect(defaultT2iModelFor('dashscope'), 'wanx2.1-t2i-turbo');
      expect(defaultT2iModelFor('openai'), 'gpt-image-1');
    });
  });
}

/// 测试辅助：轻量 mock client。
class MockClient extends http.BaseClient {
  MockClient(this._handler);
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
