import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:mc_localizer_flutter/core/http_client.dart';
import 'package:mc_localizer_flutter/core/online_dict.dart';

void main() {
  setUp(() {
    resetDictCacheForTesting();
    setDictApiBaseForTesting('https://dict.test/api/dict');
  });

  tearDown(() {
    resetHttpClientFactory();
  });

  test('命中：取 frequency 最高的译文', () async {
    setHttpClientFactoryForTesting(() => MockClient((req) async {
          expect(req.url.path, '/api/dict/search');
          expect(req.url.queryParameters['mode'], 'en2zh');
          return http.Response.bytes(
            utf8.encode(jsonEncode({
              'query': 'Cart',
              'results': [
                {'trans_name': '推车', 'origin_name': 'Cart', 'frequency': 1},
                {'trans_name': '马车', 'origin_name': 'Cart', 'frequency': 5},
                {'trans_name': '货车', 'origin_name': 'Cart', 'frequency': 2},
              ],
            })),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        }));
    final zh = await queryStandardTranslation('Cart');
    expect(zh, '马车'); // frequency 5 最高
  });

  test('未命中（无中文译名）返回 null', () async {
    setHttpClientFactoryForTesting(() => MockClient((req) async {
          return http.Response.bytes(
            utf8.encode(jsonEncode({
              'query': 'zzz',
              'results': [
                {'trans_name': 'zzz', 'origin_name': 'zzz', 'frequency': 3},
              ],
            })),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        }));
    final zh = await queryStandardTranslation('zzz');
    expect(zh, isNull);
  });

  test('网络失败/超时静默返回 null，不抛异常', () async {
    setHttpClientFactoryForTesting(() => MockClient((req) async {
          throw http.ClientException('network down');
        }));
    final zh = await queryStandardTranslation('Anything');
    expect(zh, isNull);
  });

  test('缓存：同一原文只查一次', () async {
    var calls = 0;
    setHttpClientFactoryForTesting(() => MockClient((req) async {
          calls++;
          return http.Response.bytes(
            utf8.encode(jsonEncode({
              'results': [
                {'trans_name': '铁锭', 'origin_name': 'Iron Ingot', 'frequency': 9},
              ],
            })),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        }));
    final a = await queryStandardTranslation('Iron Ingot');
    final b = await queryStandardTranslation('Iron Ingot');
    expect(a, '铁锭');
    expect(b, '铁锭');
    expect(calls, 1); // 第二次命中缓存
  });

  test('批量查询：只返回命中项', () async {
    setHttpClientFactoryForTesting(() => MockClient((req) async {
          final q = req.url.queryParameters['q'] ?? '';
          if (q.contains('Known')) {
            return http.Response.bytes(
              utf8.encode(jsonEncode({
                'results': [
                  {'trans_name': '已知', 'origin_name': 'Known', 'frequency': 4},
                ],
              })),
              200,
              headers: {'content-type': 'application/json; charset=utf-8'},
            );
          }
          return http.Response.bytes(
            utf8.encode(jsonEncode({'results': []})),
            200,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        }));
    final out = await queryStandardTranslations({
      'key1': 'Known',
      'key2': 'NotInDict',
    });
    expect(out, {'key1': '已知'});
  });
}
