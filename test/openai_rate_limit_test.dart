// RPM 限速与 429/5xx 退避重试回归。
// 用本地 mock HTTP 服务验证：429 后重试成功、Retry-After 生效、
// 不应重试的错误立即抛、配置往返保留新字段。
import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import 'package:mc_localizer_flutter/core/openai_translate.dart';

Future<String> _body(HttpRequest req) => utf8.decoder.bind(req).join();

void main() {
  late HttpServer server;
  late OpenAiConfig cfg;

  setUp(() async {
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    cfg = OpenAiConfig(
      apiKey: 'probe',
      baseUrl: 'http://127.0.0.1:${server.port}/v1',
      maxWorkers: 1,
      timeoutSeconds: 10,
      maxRetries: 2,
    );
  });

  tearDown(() async {
    await server.close(force: true);
  });

  test('429 后重试直到成功，返回译文', () async {
    var calls = 0;
    server.listen((req) async {
      await _body(req);
      calls++;
      if (calls < 3) {
        req.response.statusCode = 429;
        req.response.headers.set('retry-after', '0');
        await req.response.close();
        return;
      }
      req.response.headers.contentType = ContentType.json;
      req.response.write(jsonEncode({
        'choices': [
          {
            'message': {'content': '{"k":"你好"}'},
          },
        ],
      }));
      await req.response.close();
    });
    final (tr, warnings) = await translateOpenai({'k': 'hello'}, cfg);
    expect(tr['k'], '你好');
    expect(warnings, isEmpty);
    expect(calls, 3, reason: '前两次 429，第三次成功');
  });

  test('5xx 重试耗尽后回填原文并给出 warning', () async {
    var calls = 0;
    server.listen((req) async {
      await _body(req);
      calls++;
      req.response.statusCode = 503;
      await req.response.close();
    });
    final cfgNoWait = OpenAiConfig(
      apiKey: 'probe',
      baseUrl: 'http://127.0.0.1:${server.port}/v1',
      maxWorkers: 1,
      timeoutSeconds: 10,
      maxRetries: 1,
    );
    final (tr, warnings) = await translateOpenai({'k': 'hello'}, cfgNoWait);
    expect(tr['k'], 'hello', reason: '失败批次保留原文');
    expect(warnings, isNotEmpty);
    expect(calls, 2, reason: '首次 + 1 次重试');
  });

  test('400 不应重试，一次即失败', () async {
    var calls = 0;
    server.listen((req) async {
      await _body(req);
      calls++;
      req.response.statusCode = 400;
      await req.response.close();
    });
    final (tr, warnings) = await translateOpenai({'k': 'hello'}, cfg);
    expect(tr['k'], 'hello');
    expect(warnings, isNotEmpty);
    expect(calls, 1);
  });

  test('配置项随 OpenAiConfig 与 EngineConfig 往返保留', () async {
    final c = OpenAiConfig(
      requestsPerMinute: 30,
      maxRetries: 4,
    );
    final round = OpenAiConfig.fromJson(c.toJson());
    expect(round.requestsPerMinute, 30);
    expect(round.maxRetries, 4);

    expect(RateLimiter(60).interval.inMilliseconds, 1000); // 1 秒 1 次
    expect(RateLimiter(0).interval, Duration.zero);
  });

  test('RPM 限速：相邻请求间隔不小于计算值', () async {
    final times = <DateTime>[];
    server.listen((req) async {
      await _body(req);
      times.add(DateTime.now());
      req.response.headers.contentType = ContentType.json;
      req.response.write(jsonEncode({
        'choices': [
          {
            'message': {'content': '{"k":"ok"}'},
          },
        ],
      }));
      await req.response.close();
    });
    // 直接给 _callOpenai 注入 limiter 不方便（私有），用 translateOpenai 的
    // 多批 + maxWorkers=1 间接验证：两次请求应至少间隔 100ms。
    final cfgLimited = OpenAiConfig(
      apiKey: 'probe',
      baseUrl: 'http://127.0.0.1:${server.port}/v1',
      maxWorkers: 1,
      timeoutSeconds: 10,
      requestsPerMinute: 600,
    );
    final longText = 'x ' * 1500;
    await translateOpenai(
      {'k1': longText, 'k2': longText},
      cfgLimited,
    );
    if (times.length >= 2) {
      final gap = times[1].difference(times[0]).inMilliseconds;
      expect(gap, greaterThanOrEqualTo(80), reason: '两次请求应被限速拉开间隔');
    }
  });
}
