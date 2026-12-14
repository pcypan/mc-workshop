// OpenAI 兼容调用层：URL 归一 / 鉴权头 / 错误提取。
import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:mc_localizer_flutter/core/chat_completion.dart';
import 'package:test/test.dart';

void main() {
  test('URL 归一：结尾多余斜杠不会拼出双斜杠', () async {
    late Uri seen;
    final mock = MockClient((req) async {
      seen = req.url;
      return http.Response('{}', 200);
    });
    await postChatCompletion(
      baseUrl: 'https://api.example.com/v1///',
      apiKey: 'k',
      body: '{}',
      timeout: const Duration(seconds: 5),
      client: mock,
    );
    expect(seen.toString(), 'https://api.example.com/v1/chat/completions');
  });

  test('透传 body 与鉴权头', () async {
    late http.Request seen;
    final mock = MockClient((req) async {
      seen = req;
      return http.Response('{}', 200);
    });
    await postChatCompletion(
      baseUrl: 'https://api.example.com',
      apiKey: 'sk-test',
      body: '{"model":"m"}',
      timeout: const Duration(seconds: 5),
      client: mock,
    );
    expect(seen.method, 'POST');
    expect(seen.headers['Authorization'], 'Bearer sk-test');
    expect(seen.headers['Content-Type'], 'application/json');
    expect(seen.body, '{"model":"m"}');
  });

  test('超时按调用方给的时长生效', () async {
    final mock = MockClient((req) async {
      await Future<void>.delayed(const Duration(seconds: 3));
      return http.Response('{}', 200);
    });
    await expectLater(
      postChatCompletion(
        baseUrl: 'https://api.example.com',
        apiKey: 'k',
        body: '{}',
        timeout: const Duration(milliseconds: 80),
        client: mock,
      ),
      throwsA(isA<TimeoutException>()),
    );
  });

  test('错误提取：优先取 error.message', () {
    final r = http.Response.bytes(
      utf8.encode(jsonEncode({
        'error': {'message': '余额不足，请充值'},
      })),
      402,
    );
    expect(chatCompletionError(r), '余额不足，请充值');
  });

  test('错误提取：非 JSON 响应原样返回并截断', () {
    final html = '<html>${'x' * 400}</html>';
    final r = http.Response.bytes(utf8.encode(html), 502);
    expect(chatCompletionError(r).length, 160);
    expect(chatCompletionError(r), startsWith('<html>'));
  });

  test('错误提取：截断长度可调', () {
    final r = http.Response.bytes(utf8.encode('y' * 100), 500);
    expect(chatCompletionError(r, maxLen: 10).length, 10);
  });

  group('thinkingParamsFor 各供应商适配', () {
    const disabled = {
      'thinking': {'type': 'disabled'},
    };
    const low = {'reasoning_effort': 'low'};

    test('智谱：普通模型 disabled，GLM-5.3+ 用 reasoning_effort=low', () {
      expect(
        thinkingParamsFor('https://open.bigmodel.cn/api/paas/v4',
            model: 'glm-4.7-flash'),
        disabled,
      );
      expect(
        thinkingParamsFor('https://open.bigmodel.cn/api/paas/v4',
            model: 'glm-5.3-flash'),
        low,
      );
      expect(
        thinkingParamsFor('https://z.ai/v1', model: 'glm-4-flash-250414'),
        disabled,
      );
    });

    test('DeepSeek 官方与硅基流动：thinking.type=disabled', () {
      expect(
        thinkingParamsFor('https://api.deepseek.com/v1',
            model: 'deepseek-flash'),
        disabled,
      );
      expect(
        thinkingParamsFor('https://api.siliconflow.cn/v1',
            model: 'deepseek-ai/DeepSeek-V4.1-Flash'),
        disabled,
      );
      expect(
        thinkingParamsFor('https://api.siliconflow.cn/v1',
            model: 'Qwen/Qwen3.5-4B'),
        disabled,
      );
    });

    test('Kimi：K3 系降至 low，K2.6 用 disabled，K2.7-Code/moonshot-v1 不传', () {
      expect(
        thinkingParamsFor('https://api.moonshot.cn/v1',
            model: 'kimi-k3.1-pro'),
        low,
      );
      expect(
        thinkingParamsFor('https://api.moonshot.cn/v1', model: 'kimi-k2.6'),
        disabled,
      );
      expect(
        thinkingParamsFor('https://api.moonshot.cn/v1',
            model: 'kimi-k2.7-code'),
        isEmpty,
      );
      expect(
        thinkingParamsFor('https://api.moonshot.cn/v1',
            model: 'moonshot-v1-8k'),
        isEmpty,
      );
    });

    test('通义百炼：enable_thinking=false', () {
      expect(
        thinkingParamsFor('https://dashscope.aliyuncs.com/compatible-mode/v1',
            model: 'qwen3.8-flash'),
        {'enable_thinking': false},
      );
      expect(
        thinkingParamsFor('https://dashscope.aliyuncs.com/compatible-mode/v1',
            model: 'qwen-turbo'),
        {'enable_thinking': false},
      );
    });

    test('魔搭：Qwen 用 enable_thinking=false，Kimi K3/GLM-5.3+ 用 low', () {
      expect(
        thinkingParamsFor('https://api-inference.modelscope.cn/v1',
            model: 'Qwen/Qwen4-35B-A3B'),
        {'enable_thinking': false},
      );
      expect(
        thinkingParamsFor('https://api-inference.modelscope.cn/v1',
            model: 'moonshotai/Kimi-K3.1-Pro'),
        low,
      );
      expect(
        thinkingParamsFor('https://api-inference.modelscope.cn/v1',
            model: 'ZhipuAI/GLM-5.3'),
        low,
      );
      expect(
        thinkingParamsFor('https://api-inference.modelscope.cn/v1',
            model: 'deepseek-ai/DeepSeek-V4.1-Flash-1017'),
        disabled,
      );
    });

    test('OpenAI：GPT-5/6 与 o 系列用 low，GPT-4 系不传', () {
      expect(
        thinkingParamsFor('https://api.openai.com/v1', model: 'gpt-6.2-sol'),
        low,
      );
      expect(
        thinkingParamsFor('https://api.openai.com/v1', model: 'o3-mini'),
        low,
      );
      expect(
        thinkingParamsFor('https://api.openai.com/v1', model: 'gpt-4o-mini'),
        isEmpty,
      );
      expect(
        thinkingParamsFor('https://api.openai.com/v1', model: 'gpt-4.1-mini'),
        isEmpty,
      );
    });

    test('自定义未知接口默认尝试 thinking.type=disabled', () {
      expect(
        thinkingParamsFor('https://my.gateway/v1', model: 'my-model'),
        disabled,
      );
    });
  });

  group('postChatCompletionWithThinking 自动降级', () {
    setUp(resetThinkingParamRejectionCache);
    tearDown(resetThinkingParamRejectionCache);

    test('合并思考参数；被 400 拒绝时去掉重试并缓存', () async {
      final bodies = <Map<String, dynamic>>[];
      final mock = MockClient((req) async {
        final body = jsonDecode(req.body) as Map<String, dynamic>;
        bodies.add(body);
        if (body.containsKey('thinking')) {
          return http.Response(
            jsonEncode({
              'error': {'message': 'Unknown parameter: thinking'},
            }),
            400,
          );
        }
        return http.Response('{"ok":true}', 200);
      });
      final payload = <String, dynamic>{
        'model': 'strict-model',
        'messages': <Map<String, dynamic>>[],
      };
      final first = await postChatCompletionWithThinking(
        baseUrl: 'https://strict.example/v1',
        apiKey: 'k',
        payload: payload,
        thinkingParams: const {
          'thinking': {'type': 'disabled'},
        },
        timeout: const Duration(seconds: 5),
        client: mock,
      );
      expect(first.statusCode, 200);
      expect(bodies.length, 2);
      expect(bodies[0]['thinking'], {'type': 'disabled'});
      expect(bodies[1].containsKey('thinking'), isFalse);

      // 第二次命中缓存：直接不带 thinking，只发一次请求。
      final second = await postChatCompletionWithThinking(
        baseUrl: 'https://strict.example/v1',
        apiKey: 'k',
        payload: payload,
        thinkingParams: const {
          'thinking': {'type': 'disabled'},
        },
        timeout: const Duration(seconds: 5),
        client: mock,
      );
      expect(second.statusCode, 200);
      expect(bodies.length, 3);
      expect(bodies[2].containsKey('thinking'), isFalse);
    });

    test('无关的 400 不会触发去参数重试', () async {
      var calls = 0;
      final mock = MockClient((req) async {
        calls++;
        return http.Response(
          jsonEncode({
            'error': {'message': 'insufficient balance'},
          }),
          400,
        );
      });
      final resp = await postChatCompletionWithThinking(
        baseUrl: 'https://strict2.example/v1',
        apiKey: 'k',
        payload: {'model': 'm2', 'messages': []},
        thinkingParams: const {
          'thinking': {'type': 'disabled'},
        },
        timeout: const Duration(seconds: 5),
        client: mock,
      );
      expect(resp.statusCode, 400);
      expect(calls, 1);
    });

    test('正常情况把推理强度参数合并进请求体', () async {
      Map<String, dynamic>? seen;
      final mock = MockClient((req) async {
        seen = jsonDecode(req.body) as Map<String, dynamic>;
        return http.Response('{"ok":true}', 200);
      });
      await postChatCompletionWithThinking(
        baseUrl: 'https://api.openai.com/v1',
        apiKey: 'k',
        payload: {'model': 'gpt-6.2-sol', 'messages': []},
        thinkingParams: const {'reasoning_effort': 'low'},
        timeout: const Duration(seconds: 5),
        client: mock,
      );
      expect(seen!['reasoning_effort'], 'low');
      expect(seen!.containsKey('thinking'), isFalse);
    });
  });
}
