/// 开始栏「资源下载 → Mod 中心」的 CurseForge API Key 回退回归。
/// 搜索与版本列表共用 _getCfJson：镜像失败/无数据时带 Key 回退官方 API。
library;

import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:mc_localizer_flutter/core/http_client.dart'
    show resetHttpClientFactory, setHttpClientFactoryForTesting;
import 'package:mc_localizer_flutter/core/modpack_resources.dart'
    show configureCurseForgeApiKey;
import 'package:mc_localizer_flutter/launcher/mod_center.dart';
import 'package:test/test.dart';

class _FakeClient extends http.BaseClient {
  final http.Response Function(http.BaseRequest) handler;
  _FakeClient(this.handler);

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final r = handler(request);
    return http.StreamedResponse(
      Stream<List<int>>.fromIterable([r.bodyBytes]),
      r.statusCode,
      headers: r.headers,
    );
  }
}

const _item = CenterItem(platform: 'curseforge', id: '915201');

String _fileJson({String url = 'https://cdn.example/x.jar'}) => jsonEncode({
      'data': [
        {
          'id': 7125700,
          'fileName': 'x.jar',
          'displayName': 'v1',
          'fileLength': 10,
          'downloadUrl': url,
          'releaseType': 1,
          'gameVersions': ['1.20.1'],
          'hashes': [],
        },
      ],
    });

void main() {
  setUp(() => configureCurseForgeApiKey('test-cf-key'));
  tearDown(() {
    resetHttpClientFactory();
    configureCurseForgeApiKey('');
  });

  test('镜像有数据时不请求官方 API，也不带 Key', () async {
    final seen = <http.BaseRequest>[];
    setHttpClientFactoryForTesting(() => _FakeClient((req) {
      seen.add(req);
      return http.Response(_fileJson(), 200);
    }));

    final files = await fetchCenterFiles(_item);
    expect(files, hasLength(1));
    expect(files.first.url, 'https://cdn.example/x.jar');
    expect(seen, hasLength(1));
    expect(seen.first.url.toString(), contains('mod.mcimirror.top'));
    expect(seen.first.headers.containsKey('x-api-key'), isFalse);
  });

  test('镜像 404 时带 Key 回退官方 API', () async {
    final seen = <http.BaseRequest>[];
    setHttpClientFactoryForTesting(() => _FakeClient((req) {
      seen.add(req);
      if (req.url.toString().contains('mod.mcimirror.top')) {
        return http.Response('file not found', 404);
      }
      expect(req.headers['x-api-key'], 'test-cf-key');
      return http.Response(_fileJson(url: 'https://cdn.example/official.jar'), 200);
    }));

    final files = await fetchCenterFiles(_item);
    expect(files, hasLength(1));
    expect(files.first.url, 'https://cdn.example/official.jar');
    expect(seen, hasLength(2));
    expect(seen[1].url.toString(), contains('api.curseforge.com'));
  });

  test('镜像 200 但 data 为空时回退官方 API', () async {
    final seen = <String>[];
    setHttpClientFactoryForTesting(() => _FakeClient((req) {
      final url = req.url.toString();
      seen.add(url);
      if (url.contains('mod.mcimirror.top')) {
        return http.Response(jsonEncode({'data': []}), 200);
      }
      return http.Response(_fileJson(), 200);
    }));

    final files = await fetchCenterFiles(_item);
    expect(files, hasLength(1));
    expect(seen, hasLength(2));
    expect(seen[1], contains('api.curseforge.com'));
  });

  test('downloadUrl 为空时用统一解析兜底（同样走 Key 回退）', () async {
    final seen = <http.BaseRequest>[];
    setHttpClientFactoryForTesting(() => _FakeClient((req) {
      seen.add(req);
      final url = req.url.toString();
      if (url.contains('/mods/915201/files?pageSize=')) {
        return http.Response(_fileJson(url: ''), 200);
      }
      if (url.contains('mod.mcimirror.top')) {
        return http.Response('file not found', 404);
      }
      return http.Response(
        jsonEncode({
          'data': {
            'downloadUrl': 'https://cdn.example/fallback.jar',
            'fileName': 'x.jar',
            'fileLength': 10,
          },
        }),
        200,
      );
    }));

    final files = await fetchCenterFiles(_item);
    expect(files, hasLength(1));
    expect(files.first.url, 'https://cdn.example/fallback.jar');
    expect(seen.length, greaterThanOrEqualTo(3));
    expect(seen.last.headers['x-api-key'], 'test-cf-key');
  });
}
