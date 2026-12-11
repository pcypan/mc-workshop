/// 皮肤批量生成：一次提示词并发 N 份配方的关键行为。
/// 用 mock chat 接口验证请求数、错误隔离、进度与 canonical 降级，不打真实网络。
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:mc_localizer_flutter/core/engines.dart' show EngineConfig;
import 'package:mc_localizer_flutter/core/skin_batch.dart';
import 'package:test/test.dart';

EngineConfig _engine() => EngineConfig()
  ..baseUrl = 'https://api.example.com/v1'
  ..apiKey = 'test-key'
  ..model = 'test-model';

http.Response _jsonResponse(Map<String, dynamic> body, [int status = 200]) =>
    http.Response.bytes(
      utf8.encode(jsonEncode(body)),
      status,
      headers: {'Content-Type': 'application/json; charset=utf-8'},
    );

http.Response _recipeResponse(String name) => _jsonResponse({
      'choices': [
        {
          'message': {
            'content': jsonEncode({
              'name': name,
              'palette': {'base': '#C8CCD4'},
              'head': {'eyeStyle': 'oval'},
            }),
          }
        }
      ]
    });

class _MockClient extends http.BaseClient {
  _MockClient(this._handler);
  final Future<http.Response> Function(http.BaseRequest req) _handler;
  final List<http.BaseRequest> requests = [];

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    requests.add(request);
    final resp = await _handler(request);
    return http.StreamedResponse(
      Stream<Uint8List>.value(resp.bodyBytes),
      resp.statusCode,
      headers: resp.headers,
      request: request,
    );
  }
}

void main() {
  test('并发 3 张：发出 3 个请求，拿到 3 份独立配方，进度回调 3 次', () async {
    var n = 0;
    final client = _MockClient((_) async => _recipeResponse('候选 ${++n}'));
    final progress = <(int, int)>[];

    final out = await generateSkinBatch(
      _engine(),
      '银红机甲战士',
      count: 3,
      modelOverride: 'test-model',
      client: client,
      onProgress: (done, total) => progress.add((done, total)),
    );

    expect(out, hasLength(3));
    expect(out.every((o) => o.ok), isTrue);
    expect(client.requests, hasLength(3));
    // 用 name 区分：每张独立解析，没有串味成同一份。
    expect(out.map((o) => o.recipe!.name).toSet(), hasLength(3));
    expect(progress, hasLength(3));
    expect(progress.last, (3, 3));
    expect(out.every((o) => o.raw != null), isTrue);
  });

  test('count 钳制到 1–3：传 99 也只发 3 个请求', () async {
    final client = _MockClient((_) async => _recipeResponse('候选'));
    final out = await generateSkinBatch(
      _engine(),
      '机甲战士',
      count: 99,
      client: client,
    );
    expect(out, hasLength(3));
    expect(client.requests, hasLength(3));
  });

  test('错误隔离：一张 500 失败，其余仍成功，失败项带 error 不抛', () async {
    var n = 0;
    final client = _MockClient((_) async {
      final i = ++n;
      return i == 2
          ? _jsonResponse({'error': 'rate limited'}, 429)
          : _recipeResponse('候选 $i');
    });

    final out = await generateSkinBatch(
      _engine(),
      '机甲战士',
      count: 3,
      client: client,
    );

    expect(out, hasLength(3));
    expect(out.where((o) => o.ok), hasLength(2));
    final failed = out.singleWhere((o) => !o.ok);
    expect(failed.error, isNotNull);
    expect(failed.recipe, isNull);
    expect(failed.index, 1);
  });

  test('canonical 角色自动降为 1 张，不发网络请求也标记 fromPreset', () async {
    final client = _MockClient((_) async => _recipeResponse('不该被调用'));

    final out = await generateSkinBatch(
      _engine(),
      '超人',
      count: 3,
      client: client,
    );

    expect(out, hasLength(1));
    expect(client.requests, isEmpty);
    expect(out.single.ok, isTrue);
    expect(out.single.fromPreset, isTrue);
  });

  test('空角色名抛 ArgumentError，不静默出图', () async {
    expect(
      () => generateSkinBatch(_engine(), '   ', count: 2),
      throwsA(isA<ArgumentError>()),
    );
  });
}
