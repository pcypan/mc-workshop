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

  // -------------------------------------------------------------------
  // 思考模式开关（已适配所有供应商）
  //
  // 智谱 flash 系列默认带思维链：实测一次词条批翻输出 551 token，其中 521
  // 都被内部推理吃掉，真正的 JSON 只有 30 个。加上 thinking.type=disabled
  // 后降到 9 token，直接省掉两个数量级的开销与延迟。
  //
  // 现在所有接口都按供应商/模型发送关闭或最低档思考字段；自定义/未知网关
  // 默认尝试 thinking.type=disabled，若服务端拒绝会自动去掉重试并缓存。
  // -------------------------------------------------------------------
  test('超时的大批次自动拆半重试，子批成功即返回译文', () async {
    var calls = 0;
    server.listen((req) async {
      final raw = await _body(req);
      final decoded = jsonDecode(raw) as Map<String, dynamic>;
      final messages = decoded['messages'] as List;
      final userMsg = (messages.last as Map)['content'].toString();
      final obj =
          jsonDecode(userMsg.substring(userMsg.indexOf('{'))) as Map;
      calls++;
      // 4 条的大批次故意拖过 1 秒超时；拆成 2 条的小批立即返回。
      if (obj.length > 2) {
        await Future<void>.delayed(const Duration(milliseconds: 1500));
      }
      req.response.headers.contentType = ContentType.json;
      req.response.write(jsonEncode({
        'choices': [
          {
            'message': {
              'content': jsonEncode({
                for (final k in obj.keys) k: '译_${obj[k]}',
              }),
            },
          },
        ],
      }));
      try {
        await req.response.close();
      } catch (_) {}
    });
    final cfgFastTimeout = OpenAiConfig(
      apiKey: 'probe',
      baseUrl: 'http://127.0.0.1:${server.port}/v1',
      maxWorkers: 1,
      timeoutSeconds: 1,
      maxRetries: 0,
    );
    final (tr, warnings) = await translateOpenai(
      {'a': 'Alpha', 'b': 'Beta', 'c': 'Gamma', 'd': 'Delta'},
      cfgFastTimeout,
    );
    expect(tr, {
      'a': '译_Alpha',
      'b': '译_Beta',
      'c': '译_Gamma',
      'd': '译_Delta',
    });
    expect(warnings, isEmpty);
    expect(calls, greaterThanOrEqualTo(3), reason: '1 次超时 + 2 个子批');
  });

  test('自定义/本地地址也带关闭思考字段，response_format 始终保留', () async {
    Map<String, dynamic>? captured;
    server.listen((req) async {
      final raw = await _body(req);
      captured = jsonDecode(raw) as Map<String, dynamic>;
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
    // 本地 mock 地址识别不到供应商，走自定义分支：默认带 thinking disabled，
    // 被拒绝时由 postChatCompletionWithThinking 自动去掉重试。
    final cfgLocal = OpenAiConfig(
      apiKey: 'probe',
      baseUrl: 'http://127.0.0.1:${server.port}/v1',
      maxWorkers: 1,
      timeoutSeconds: 10,
    );
    await translateOpenai({'k': 'hello'}, cfgLocal);
    expect(captured, isNotNull);
    expect(captured!['thinking'], {'type': 'disabled'},
        reason: '自定义地址默认尝试关闭思考');
    expect(captured!.containsKey('response_format'), isTrue,
        reason: 'response_format 是通用字段，应始终带上');
  });
}
