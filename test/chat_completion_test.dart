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
}
