/// 整合包链接爬虫单测：网盘链接提取（纯函数）+ 三源错误隔离。
library;

import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';

import 'package:mc_localizer_flutter/core/http_client.dart'
    show resetHttpClientFactory, setHttpClientFactoryForTesting;
import 'package:mc_localizer_flutter/launcher/modpack_link_crawler.dart'
    show
        ModpackLink,
        cleanBiliTitle,
        crawlModpackLinks,
        extractNetdiskLinks,
        resetBilibiliCacheForTesting;

void main() {
  group('extractNetdiskLinks', () {
    test('识别常见网盘域名并标注来源', () {
      final html = '''
      <div class="links">
        <a href="https://pan.quark.cn/s/abc123">夸克分享</a>
        <a href="https://pan.baidu.com/s/1xyz?pwd=1234">百度分享</a>
        <a href="https://www.aliyundrive.com/s/foobar">阿里分享</a>
        <a href="https://www.123pan.com/s/abcd">123 分享</a>
        <a href="https://cloud.189.cn/t/token">天翼分享</a>
      </div>''';
      final links = extractNetdiskLinks(html);
      expect(links.length, 5);
      expect(links.map((l) => l.source).toSet(), {'netdisk'});
      expect(
        links.map((l) => l.description).every((d) => d.contains('分享链接')),
        isTrue,
      );
    });

    test('解码 &amp; 后的 query 完整保留，且按 URL 去重', () {
      final html =
          '<a href="https://pan.quark.cn/s/a?x=1&amp;y=2">A</a> '
          '<span>https://pan.quark.cn/s/a?x=1&amp;y=2</span>';
      final links = extractNetdiskLinks(html);
      expect(links.length, 1);
      expect(links.single.url, contains('x=1&y=2'));
      expect(links.single.url, isNot(contains('&amp;')));
    });

    test('标题用整合包名，缺省时用网盘名', () {
      final links = extractNetdiskLinks(
        '<a href="https://pan.quark.cn/s/x">x</a>',
        title: '我的世界整合包',
      );
      expect(links.single.title, '我的世界整合包');
      final noTitle = extractNetdiskLinks('<a href="https://pan.quark.cn/s/x">x</a>');
      expect(noTitle.single.title, '夸克网盘');
    });

    test('忽略非网盘域名与危险协议', () {
      final html = '''
      <a href="https://example.com/pack">官网</a>
      <a href="javascript:alert(1)">脚本</a>
      <a href="file:///C:/secret">本地</a>''';
      expect(extractNetdiskLinks(html), isEmpty);
    });

    test('空输入不抛异常', () {
      expect(extractNetdiskLinks(''), isEmpty);
      expect(extractNetdiskLinks('<html></html>'), isEmpty);
    });

    test('netdisk 来源标签为「网盘」', () {
      const link = ModpackLink(
        source: 'netdisk',
        title: 't',
        description: 'd',
        url: 'https://pan.quark.cn/s/x',
      );
      expect(link.sourceLabel, '网盘');
    });

    test('清理 B站搜索标题高亮标签', () {
      expect(
        cleanBiliTitle('[<em class="keyword">我的世界</em>]所有整合包下载'),
        '[我的世界]所有整合包下载',
      );
    });

    test('粘在链接尾部的提取码被拆到描述里', () {
      final links = extractNetdiskLinks(
        'https://www.123pan.com/s/ZdASVv-5KxGv.html%E6%8F%90%E5%8F%96%E7%A0%81:jH2Y',
      );
      expect(links.single.url, 'https://www.123pan.com/s/ZdASVv-5KxGv.html');
      expect(links.single.description, contains('提取码:jH2Y'));
    });

    test('畸形百分号提取码不抛异常且链接仍保留', () {
      final links = extractNetdiskLinks(
        'https://pan.quark.cn/s/abc%E6%8F%90%E5%8F%96%E7%A0%81:%FF%FE',
      );
      expect(links, hasLength(1));
      expect(links.single.url, 'https://pan.quark.cn/s/abc');
      expect(links.single.description, isNot(contains('提取码')));
    });

    test('识别动态子域（蓝奏云 / 123 云盘分享域 / 迅雷 / 微云）', () {
      final links = extractNetdiskLinks('''
        <a href="https://wwbfq.lanzouu.com/iaKaM3p6huqd">蓝奏</a>
        <a href="https://1829907340.share.123865.com/123pan/snAtjv">123</a>
        <a href="https://pan.xunlei.com/s/VOxsGEhDXfhCU9TS16Eob5HgA1">迅雷</a>
        <a href="https://share.weiyun.com/5bc0BAQo">微云</a>
      ''');
      expect(links.map((l) => l.description), containsAll([
            '蓝奏云分享链接',
            '123 云盘分享链接',
            '迅雷云盘分享链接',
            '微云分享链接',
          ]));
    });
  });

  group('crawlModpackLinks 错误隔离', () {
    setUp(() {
      setHttpClientFactoryForTesting(
        () => MockClient((_) async => http.Response('boom', 500)),
      );
    });

    tearDown(() => resetHttpClientFactory());

    test('所有源失败时返回空结果而不是抛异常', () async {
      final result = await crawlModpackLinks(limit: 3);
      expect(result.isEmpty, isTrue);
      expect(result.links, isEmpty);
      expect(result.errors, isNotEmpty);
    });

    test('关闭网盘源时不发起详情页请求', () async {
      final result = await crawlModpackLinks(
        limit: 3,
        includeMcmod: false,
        includeNetdisk: false,
      );
      expect(result.links, isEmpty);
    });
  });

  group('crawlModpackLinks 分类与分页', () {
    tearDown(() => resetHttpClientFactory());

    test('category=modrinth 只请求 Modrinth，page=2 带 offset=20', () async {
      final urls = <String>[];
      setHttpClientFactoryForTesting(() => MockClient((req) async {
            urls.add(req.url.toString());
            return http.Response(
              '{"hits":[{"slug":"pack-a","project_id":"1","title":"Pack A",'
              '"description":"desc","downloads":100,"project_type":"modpack"}]}',
              200,
              headers: {'content-type': 'application/json'},
            );
          }));

      final result = await crawlModpackLinks(
        category: 'modrinth',
        page: 2,
        pageSize: 20,
      );
      expect(result.links, hasLength(1));
      expect(result.links.single.source, 'modrinth');
      expect(urls, hasLength(1));
      expect(urls.single, contains('api.modrinth.com'));
      expect(urls.single, contains('offset=20'));
      expect(urls.single, isNot(contains('mod.mcimirror.top')));
    });

    test('category=mcmod 只请求 MC百科，page=2 传给搜索页', () async {
      final html = File('test/fixtures/mcmod_search.html').readAsStringSync();
      final urls = <String>[];
      setHttpClientFactoryForTesting(() => MockClient((req) async {
            urls.add(req.url.toString());
            return http.Response(html, 200);
          }));

      await crawlModpackLinks(category: 'mcmod', page: 2, pageSize: 20);
      expect(urls, isNotEmpty);
      expect(urls.every((u) => u.contains('search.mcmod.cn')), isTrue);
      expect(urls.first, contains('page=2'));
      expect(urls.any((u) => u.contains('api.modrinth.com')), isFalse);
    });

    test('category=netdisk 只请求 B站，不再请求 MC百科', () async {
      resetBilibiliCacheForTesting();
      final urls = <String>[];
      setHttpClientFactoryForTesting(() => MockClient((req) async {
            urls.add(req.url.toString());
            if (req.url.toString().contains('search/type')) {
              return http.Response(
                '{"code":0,"data":{"result":[]}}',
                200,
                headers: {'content-type': 'application/json'},
              );
            }
            return http.Response('boom', 500);
          }));

      await crawlModpackLinks(category: 'netdisk', page: 1, pageSize: 20);
      expect(urls.length, 2); // 视频 + 专栏两条搜索。
      expect(urls.every((u) => u.contains('api.bilibili.com')), isTrue);
      expect(urls.every((u) => u.contains('page=1')), isTrue);
      expect(urls.any((u) => u.contains('mcmod.cn')), isFalse);
    });
  });

  group('B站网盘链接抓取', () {
    setUp(() => resetBilibiliCacheForTesting());
    tearDown(() => resetHttpClientFactory());

    // 按 search_type 返回对应结构：video 用 bvid+description，article 用 desc。
    String searchResponse(List<String> bvids, {bool article = false}) => jsonEncode({
          'code': 0,
          'data': {
            'result': [
              for (final bv in bvids)
                if (article)
                  {
                    'id': bv,
                    'title': '我的世界整合包图文 $bv',
                    'author': '测试UP',
                    'desc': '整合包下载：https://pan.quark.cn/s/$bv',
                  }
                else
                  {
                    'bvid': bv,
                    'title': '我的世界整合包分享 $bv',
                    'author': '测试UP',
                    'description': '整合包下载',
                  },
              if (article)
                {
                  'id': 'unrelated',
                  'title': '红石教程',
                  'desc': '红石机器建造教学',
                }
              else
                {
                  'bvid': 'BVunrelated',
                  'title': '红石教程',
                  'description': '红石机器建造教学',
                },
            ],
          },
        });

    String viewResponse(String bvid, String desc) => jsonEncode({
          'code': 0,
          'data': {
            'bvid': bvid,
            'title': '整合包 $bvid',
            'desc': desc,
          },
        });

    test('从视频简介提取网盘链接，过滤无关视频', () async {
      final requested = <String>[];
      setHttpClientFactoryForTesting(() => MockClient((req) async {
            requested.add(req.url.toString());
            if (req.url.toString().contains('search/type')) {
              final isArticle = Uri.parse(req.url.toString())
                      .queryParameters['search_type'] ==
                  'article';
              return http.Response(
                isArticle ? searchResponse([], article: true) : searchResponse(['BV1', 'BV2']),
                200,
                headers: {'content-type': 'application/json'},
              );
            }
            final bv = Uri.parse(req.url.toString()).queryParameters['bvid'];
            return http.Response(
              viewResponse(
                bv ?? '',
                '夸克：https://pan.quark.cn/s/$bv 百度：https://pan.baidu.com/s/$bv',
              ),
              200,
              headers: {'content-type': 'application/json'},
            );
          }));

      final result = await crawlModpackLinks(
        category: 'netdisk',
        page: 1,
        pageSize: 20,
      );
      // 2 个整合包视频 × 2 个网盘链接 = 4 条；无关视频未请求详情。
      expect(result.links, hasLength(4));
      expect(result.links.every((l) => l.source == 'netdisk'), isTrue);
      expect(requested.any((u) => u.contains('BVunrelated')), isFalse);
      expect(result.errors, isEmpty);
    });

    test('每条视频最多取 3 个链接，且跨视频去重', () async {
      setHttpClientFactoryForTesting(() => MockClient((req) async {
            if (req.url.toString().contains('search/type')) {
              final isArticle = Uri.parse(req.url.toString())
                      .queryParameters['search_type'] ==
                  'article';
              return http.Response(
                isArticle ? searchResponse([], article: true) : searchResponse(['BV1', 'BV2']),
                200,
                headers: {'content-type': 'application/json'},
              );
            }
            return http.Response(
              viewResponse(
                'x',
                'https://pan.quark.cn/s/a https://pan.baidu.com/s/b '
                'https://alipan.com/s/c https://pan.quark.cn/s/d',
              ),
              200,
              headers: {'content-type': 'application/json'},
            );
          }));

      final result = await crawlModpackLinks(
        category: 'netdisk',
        page: 2,
        pageSize: 20,
      );
      // 两个视频返回相同链接 → 去重后 3 个；page=2 传给搜索接口。
      expect(result.links, hasLength(3));
      expect(result.links.map((l) => l.url).toSet(), hasLength(3));
    });

    test('简介缓存命中时不重复请求视频详情', () async {
      final viewCalls = <String>[];
      setHttpClientFactoryForTesting(() => MockClient((req) async {
            if (req.url.toString().contains('search/type')) {
              final isArticle = Uri.parse(req.url.toString())
                      .queryParameters['search_type'] ==
                  'article';
              return http.Response(
                isArticle ? searchResponse([], article: true) : searchResponse(['BVCache']),
                200,
                headers: {'content-type': 'application/json'},
              );
            }
            viewCalls.add(req.url.toString());
            return http.Response(
              viewResponse('BVCache', 'https://pan.quark.cn/s/cache'),
              200,
              headers: {'content-type': 'application/json'},
            );
          }));

      await crawlModpackLinks(category: 'netdisk', page: 1, pageSize: 20);
      await crawlModpackLinks(category: 'netdisk', page: 1, pageSize: 20);
      expect(viewCalls, hasLength(1));
    });

    test('专栏图文帖从搜索摘要直接提取网盘链接，过滤无关帖', () async {
      final requested = <String>[];
      setHttpClientFactoryForTesting(() => MockClient((req) async {
            requested.add(req.url.toString());
            // 视频搜索返回空，只让专栏出链接。
            return http.Response(
              searchResponse(['A1', 'A2'], article: true),
              200,
              headers: {'content-type': 'application/json'},
            );
          }));

      final result = await crawlModpackLinks(
        category: 'netdisk',
        page: 1,
        pageSize: 20,
      );
      // 两篇整合包图文帖各 1 个链接 = 2 条；无关帖未产出，且未请求视频详情。
      expect(result.links, hasLength(2));
      expect(
        result.links.every((l) => l.description.contains('B站专栏')),
        isTrue,
      );
      expect(requested.any((u) => u.contains('/view?')), isFalse);
      expect(result.errors, isEmpty);
    });

    test('专栏与视频链接合并去重', () async {
      setHttpClientFactoryForTesting(() => MockClient((req) async {
            final isArticle = Uri.parse(req.url.toString())
                    .queryParameters['search_type'] ==
                'article';
            if (isArticle) {
              return http.Response(
                searchResponse(['A1'], article: true),
                200,
                headers: {'content-type': 'application/json'},
              );
            }
            if (req.url.toString().contains('search/type')) {
              return http.Response(
                searchResponse(['BV1']),
                200,
                headers: {'content-type': 'application/json'},
              );
            }
            // 视频详情返回与专栏相同的链接 → 应被去重。
            return http.Response(
              viewResponse('BV1', 'https://pan.quark.cn/s/A1'),
              200,
              headers: {'content-type': 'application/json'},
            );
          }));

      final result = await crawlModpackLinks(
        category: 'netdisk',
        page: 1,
        pageSize: 20,
      );
      expect(result.links, hasLength(1));
      expect(result.links.single.url, contains('/A1'));
    });

    test('搜索接口报错时返回错误而不是抛异常', () async {
      setHttpClientFactoryForTesting(() => MockClient((_) async => http.Response(
            jsonEncode({'code': -412, 'message': '风险验证'}),
            200,
            headers: {'content-type': 'application/json'},
          )));
      final result = await crawlModpackLinks(
        category: 'netdisk',
        page: 1,
        pageSize: 20,
      );
      expect(result.isEmpty, isTrue);
      expect(result.errors['netdisk'], contains('B站搜索接口异常'));
    });
  });

  group('crawlModpackLinks 分类与分页（续）', () {
    tearDown(() => resetHttpClientFactory());

    test('满页时 hasMore=true，空页时 hasMore=false', () async {
      setHttpClientFactoryForTesting(() => MockClient((_) async => http.Response(
            '{"hits":[]}',
            200,
            headers: {'content-type': 'application/json'},
          )));
      final empty = await crawlModpackLinks(
        category: 'modrinth',
        page: 1,
        pageSize: 20,
      );
      expect(empty.hasMore, isFalse);

      final hits = List.generate(
        20,
        (i) => '{"slug":"p$i","project_id":"$i","title":"P$i",'
            '"description":"d","downloads":$i,"project_type":"modpack"}',
      ).join(',');
      setHttpClientFactoryForTesting(() => MockClient((_) async => http.Response(
            '{"hits":[$hits]}',
            200,
            headers: {'content-type': 'application/json'},
          )));
      final full = await crawlModpackLinks(
        category: 'modrinth',
        page: 1,
        pageSize: 20,
      );
      expect(full.hasMore, isTrue);
      expect(full.links, hasLength(20));
    });
  });
}
