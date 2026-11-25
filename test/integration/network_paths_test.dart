/// 网络路径端到端测试：通过可注入的 http client 工厂喂假响应，
/// 验证「HTML 改版 / 空结果 / HTTP 错误 / 超时」等真实故障形态下
/// MC百科解析链路的行为。这些路径此前无法覆盖，正是历史 bug 的藏身处。
library;

import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:mc_localizer_flutter/core/data_source.dart';
import 'package:mc_localizer_flutter/core/http_client.dart';
import 'package:mc_localizer_flutter/launcher/center_zh_names.dart';
import 'package:mc_localizer_flutter/launcher/mcmod_center.dart';
import 'package:mc_localizer_flutter/launcher/mod_center.dart'
    show CenterItem, CenterPlatform, searchCenter;
import 'package:test/test.dart';

/// 用真实夹具的字节构造响应：夹具含少量非法字符，用 Response.bytes
/// 直接给字节可绕开 http.Response(String) 的字符校验。
http.Response _fixtureResponse(String path, [int status = 200]) =>
    http.Response.bytes(File(path).readAsBytesSync(), status);

http.Response _htmlResponse(String html, [int status = 200]) =>
    http.Response.bytes(utf8.encode(html), status);

void _inject(http.Client client) =>
    setHttpClientFactoryForTesting(() => client);

void main() {
  tearDown(() {
    resetHttpClientFactory();
    clearZhNameCacheForTest();
  });

  group('searchMcmod 经注入 client', () {
    test('正常 HTML 返回解析结果', () async {
      _inject(MockClient((req) async {
        return _fixtureResponse('test/fixtures/mcmod_search.html');
      }));
      final hits = await searchMcmod('JEI');
      expect(hits, isNotEmpty);
      expect(hits.any((h) => h.title.contains('JEI')), isTrue);
    });

    test('HTTP 500 抛明确异常（而非静默空列表）', () async {
      _inject(MockClient((req) async {
        return _htmlResponse('server error', 500);
      }));
      expect(
        searchMcmod('JEI'),
        throwsA(isA<Exception>().having(
          (e) => e.toString(),
          'message',
          contains('HTTP 500'),
        )),
      );
    });

    test('改版 HTML 抛解析失效异常（不再静默当成无结果）', () async {
      _inject(MockClient((req) async {
        return _htmlResponse('<html><body>站点已改版</body></html>');
      }));
      expect(
        searchMcmod('whatever'),
        throwsA(
          isA<DataSourceParseException>().having(
            (e) => e.uiMessage,
            'uiMessage',
            contains('切换'),
          ),
        ),
      );
    });

    test('正常页面结构但无结果项时仍返回空列表', () async {
      // 页面结构可识别（含 mcmod.cn 标记），只是没有命中条目 → 真的无结果。
      _inject(MockClient((req) async {
        return _htmlResponse(
          '<html><body><div class="search-result-list"></div>'
          '<footer>mcmod.cn</footer></body></html>',
        );
      }));
      expect(await searchMcmod('nope'), isEmpty);
    });

    test('网络异常向上传播，不吞错', () async {
      _inject(MockClient((req) async {
        throw const SocketException('connection refused');
      }));
      expect(searchMcmod('JEI'), throwsA(isA<SocketException>()));
    });
  });

  group('中文名反查经注入 client', () {
    test('真实 HTML 能查到中文名并写入缓存', () async {
      var calls = 0;
      _inject(MockClient((req) async {
        calls++;
        return _fixtureResponse('test/fixtures/mcmod_search.html');
      }));
      final zh = await lookupMcmodZhNames([
        _item('jei', 'JEI物品管理器'),
      ]);
      expect(calls, 1);
      expect(zh.containsKey('modrinth:jei'), isTrue);
      // 第二次命中缓存，不再发请求
      final zh2 = await lookupMcmodZhNames([
        _item('jei', 'JEI物品管理器'),
      ]);
      expect(calls, 1);
      expect(zh2, equals(zh));
    });

    test('HTTP 错误时中文名反查静默降级（不影响主流程）', () async {
      _inject(MockClient((req) async {
        return _htmlResponse('bad', 503);
      }));
      final zh = await lookupMcmodZhNames([_item('jei', 'JEI')]);
      expect(zh, isEmpty);
    });
  });

  group('searchCenter 数据源失效检测', () {
    test('Modrinth 接口结构变更时抛解析失效异常', () async {
      _inject(MockClient((req) async {
        // HTTP 200 但 JSON 里没有 hits 字段：接口结构变了。
        return _htmlResponse('{"unexpected":"shape"}', 200);
      }));
      expect(
        searchCenter('JEI', platform: CenterPlatform.modrinth),
        throwsA(isA<DataSourceParseException>()),
      );
    });

    test('正常 hits 结构仍可搜索成功', () async {
      _inject(MockClient((req) async {
        return _htmlResponse(
          jsonEncode({
            'hits': [
              {
                'project_id': 'abc',
                'slug': 'jei',
                'title': 'JEI',
                'description': '物品管理',
                'categories': [],
                'versions': ['1.20.1'],
                'downloads': 100,
                'project_type': 'mod',
              },
            ],
          }),
          200,
        );
      }));
      final r = await searchCenter('JEI', platform: CenterPlatform.modrinth);
      expect(r, hasLength(1));
      expect(r.single.title, 'JEI');
    });
  });

  group('fetchMcmodFiles 经注入 client', () {
    test('真实下载页 HTML 解析出版本列表', () async {
      _inject(MockClient((req) async => _fixtureResponse('test/fixtures/mcmod_download.html')));
      final files = await fetchMcmodFiles(
        McmodHit(
          id: '459',
          title: 'JEI',
          url: 'https://www.mcmod.cn/class/459.html',
          type: McmodType.mod,
        ),
      );
      expect(files, isNotEmpty);
    });
  });
}

CenterItem _item(String id, String title) => CenterItem(
      platform: 'modrinth',
      id: id,
      slug: id,
      title: title,
      description: '',
      iconUrl: null,
      pageUrl: '',
    );
