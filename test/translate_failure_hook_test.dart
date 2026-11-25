// 翻译失败钩子回归：缺键与批次调用失败都要逐条上报给失败队列。
import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import 'package:mc_localizer_flutter/core/openai_translate.dart';

void main() {
  late HttpServer server;
  late OpenAiConfig cfg;
  var mode = 'missing';

  setUp(() async {
    mode = 'missing';
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((req) async {
      final body = await utf8.decoder.bind(req).join();
      if (mode == 'http500') {
        req.response.statusCode = 500;
        req.response.write('{"error":"boom"}');
        await req.response.close();
        return;
      }
      final decoded = jsonDecode(body) as Map<String, dynamic>;
      final messages = decoded['messages'] as List;
      final userMsg = (messages.last as Map)['content'].toString();
      final obj = jsonDecode(userMsg.substring(userMsg.indexOf('{'))) as Map;
      // 故意漏掉最后一个键，触发 missingKey 失败。
      final keys = obj.keys.toList()..sort();
      final content = jsonEncode({
        for (final k in keys.where((k) => k != keys.last)) k: '译-${obj[k]}',
      });
      req.response.headers.contentType = ContentType.json;
      req.response.write(jsonEncode({
        'choices': [
          {
            'message': {'content': content},
          },
        ],
      }));
      await req.response.close();
    });
    cfg = OpenAiConfig(
      apiKey: 'probe',
      baseUrl: 'http://127.0.0.1:${server.port}/v1',
      maxWorkers: 1,
      timeoutSeconds: 10,
      maxRetries: 0,
    );
  });

  tearDown(() async {
    await server.close(force: true);
  });

  test('模型漏返键时逐条上报 missingKey', () async {
    final failures = <(String, String, String)>[];
    await translateOpenai(
      {'a': 'Alpha', 'b': 'Beta'},
      cfg,
      onFailure: (key, source, reason, kind) {
        failures.add((key, source, kind));
      },
    );
    expect(failures.length, 1);
    expect(failures.first.$1, 'b');
    expect(failures.first.$3, 'missingKey');
  });

  test('整批调用失败时每个键都上报 batch', () async {
    mode = 'http500';
    final keys = <String>[];
    await translateOpenai(
      {'a': 'Alpha', 'b': 'Beta'},
      cfg,
      onFailure: (key, source, reason, kind) {
        if (kind == 'batch') keys.add(key);
      },
    );
    expect(keys, unorderedEquals(['a', 'b']));
  });
}
