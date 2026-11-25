// 断点续译回归：翻译中途取消时，已完成批次必须保留在外部 sink / 缓存里，
// 重跑时命中缓存跳过已译词条，不重复请求。
import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import 'package:mc_localizer_flutter/core/openai_translate.dart';

class _Cancel implements Exception {
  const _Cancel();
}

void main() {
  late HttpServer server;
 late OpenAiConfig cfg;
  final requestedTexts = <String>[];

  setUp(() async {
    requestedTexts.clear();
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((req) async {
      final subset = <String, String>{};
      // 从请求体里抠出 user message 的 JSON 词条。
      final body = await utf8.decoder.bind(req).join();
      final decoded = jsonDecode(body) as Map<String, dynamic>;
      final messages = decoded['messages'] as List;
      final userMsg = (messages.last as Map)['content'].toString();
      final jsonStart = userMsg.indexOf('{');
      if (jsonStart >= 0) {
        final obj = jsonDecode(userMsg.substring(jsonStart)) as Map;
        obj.forEach((k, v) => subset[k.toString()] = v.toString());
      }
      for (final k in subset.keys) {
        requestedTexts.add(subset[k]!);
      }
      await Future<void>.delayed(const Duration(milliseconds: 10));
      final content = jsonEncode({
        for (final e in subset.entries) e.key: '译-${e.value}',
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
    );
  });

  tearDown(() async {
    await server.close(force: true);
  });

  test('取消时外部 sink 保留已完成批次的结果', () async {
    // 长文本强制切成多批（token batching 按 6000 token / 40 条切分）。
    final longText = 'word ' * 1500;
    final flat = {for (var i = 0; i < 6; i++) 'k$i': '$longText#$i'};
    final sink = <String, String>{};
    var calls = 0;
    Object? caught;
    try {
      await translateOpenai(
        flat,
        cfg,
        progressCb: (done, total) {
          calls++;
          // 第 2 批完成后取消（第 1 批已完成并写入 sink）。
          if (calls >= 2) throw const _Cancel();
        },
        translationsOut: sink,
      );
    } catch (e) {
      caught = e;
    }
    expect(calls, greaterThanOrEqualTo(2), reason: '应产生多个批次');
    expect(caught, isA<_Cancel>());
    expect(sink.isNotEmpty, isTrue, reason: '取消时已完成批次的译文必须保留');
    expect(sink.values.every((v) => v.startsWith('译-')), isTrue);
  });

  test('缓存增量落盘：取消后重跑只请求未译词条', () async {
    final tmp = await Directory.systemTemp.createTemp('resume_cache');
    addTearDown(() => tmp.delete(recursive: true));
    final cachePath = '${tmp.path}${Platform.pathSeparator}cache.json';
    final cache = TranslateCache(cachePath);
    final longText = 'word ' * 1500;
    final flat = {for (var i = 0; i < 6; i++) 'k$i': '$longText#$i'};
    var cancels = 0;
    var firstRoundCancelled = false;

    // 第一轮：翻译到第 2 批就取消（缓存应已增量落盘第 1 批）。
    try {
      await cachedTranslate(
        flat,
        cfg,
        cache,
        progressCb: (done, total) {
          cancels++;
          if (cancels >= 2) throw const _Cancel();
        },
      );
    } catch (e) {
      firstRoundCancelled = e is _Cancel;
    }
    expect(firstRoundCancelled, isTrue, reason: '第一轮必须真的中途取消');
    // 第二轮请求数应少于第一轮（命中缓存的词条不再请求）。
    // 若缓存没落盘，第二轮会请求全部 8 条，下面断言即失败。
    requestedTexts.clear();
    final (secondTr, _) = await cachedTranslate(flat, cfg, cache);
    expect(secondTr.length, 6);
    expect(
      requestedTexts.length,
      lessThan(6),
      reason: '重跑应命中已落盘缓存，跳过部分词条',
    );
  });
}
