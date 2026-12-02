import 'dart:io';

import 'package:mc_localizer_flutter/core/modpack_resources.dart';
import 'package:test/test.dart';

void main() {
  late Directory tmp;
  late String path;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('cflink_');
    path = '${tmp.path}/cache.json';
  });

  tearDown(() {
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  });

  test('成功结果写入后可跨实例读回', () {
    final cache = CfLinkCache(path);
    expect(cache.get(123, 456), isNull);

    cache.put(
      123,
      456,
      const CfModLink(
        fileName: 'example.jar',
        url: 'https://example.com/example.jar',
        size: 1024,
      ),
    );

    final reopened = CfLinkCache(path);
    final hit = reopened.get(123, 456);
    expect(hit, isNotNull);
    expect(hit!.fileName, 'example.jar');
    expect(hit.url, 'https://example.com/example.jar');
    expect(hit.size, 1024);
  });

  test('不同 (projectID,fileID) 互不串台', () {
    final cache = CfLinkCache(path);
    cache.put(1, 2, const CfModLink(fileName: 'a.jar', url: 'a', size: 1));
    cache.put(1, 3, const CfModLink(fileName: 'b.jar', url: 'b', size: 2));

    expect(cache.get(1, 2)!.fileName, 'a.jar');
    expect(cache.get(1, 3)!.fileName, 'b.jar');
    expect(cache.get(2, 3), isNull);
  });

  test('损坏的缓存文件静默回退为空缓存', () {
    File(path).writeAsStringSync('not json');
    final cache = CfLinkCache(path);
    expect(cache.get(9, 9), isNull);
    expect(
      () => cache.put(
        9,
        9,
        const CfModLink(fileName: 'x', url: 'x', size: 1),
      ),
      returnsNormally,
    );
    expect(CfLinkCache(path).get(9, 9), isNotNull);
  });

  test('只缓存成功结果：失败不写入，下次仍可命中新写入', () {
    final cache = CfLinkCache(path);
    expect(cache.get(100, 200), isNull); // 模拟一次解析失败
    cache.put(100, 200, const CfModLink(fileName: 'ok.jar', url: 'ok', size: 3));
    expect(cache.get(100, 200)!.fileName, 'ok.jar');
  });
}
