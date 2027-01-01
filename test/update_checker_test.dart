import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/update_checker.dart';

void main() {
  group('内置下载地址', () {
    test('默认安装包入口为不绑定版本的 Latest 发布页', () {
      expect(kDefaultDownloadUrl, isNotEmpty);
      expect(
        kDefaultDownloadUrl,
        'https://github.com/pcypan/mc-workshop/releases/latest',
      );
      expect(kDefaultDownloadUrl, isNot(contains('/download/v')));
    });

    test('便携版入口同样使用 Latest 发布页', () {
      expect(kPortableDownloadUrl, isNotEmpty);
      expect(
        kPortableDownloadUrl,
        'https://github.com/pcypan/mc-workshop/releases/latest',
      );
      expect(kPortableDownloadUrl, isNot(contains('/download/v')));
    });

    test('能识别旧版本自动保存的官方安装包固定直链', () {
      expect(
        isPinnedOfficialInstallerUrl(
          'https://github.com/pcypan/mc-workshop/releases/download/'
          'v1.10.37/MCWorkshop_Setup_v1.10.37.exe',
        ),
        isTrue,
      );
      expect(
        isPinnedOfficialInstallerUrl('https://pan.quark.cn/s/abc123'),
        isFalse,
      );
      expect(
        isPinnedOfficialInstallerUrl(
          'https://github.com/other/repo/releases/download/'
          'v1.0.0/Setup.exe',
        ),
        isFalse,
      );
    });
  });

  group('compareVersion 版本比较', () {
    test('相同版本返回 0', () {
      expect(compareVersion('1.2', '1.2.0'), 0);
      expect(compareVersion('v1.2.0', '1.2'), 0);
    });
    test('正确判断大小', () {
      expect(compareVersion('1.3.0', '1.2.9'), greaterThan(0));
      expect(compareVersion('1.2', '1.10'), lessThan(0));
      expect(compareVersion('2.0.0', '1.99.99'), greaterThan(0));
    });
    test('忽略预发布后缀与 v 前缀', () {
      expect(compareVersion('v1.3.0-beta', '1.2.0'), greaterThan(0));
      expect(compareVersion('1.3', '1.3.0-rc1'), 0);
    });
    test('位数不等时缺项按 0', () {
      expect(compareVersion('1.2.1', '1.2'), greaterThan(0));
      expect(compareVersion('1.2', '1.2.1'), lessThan(0));
    });
  });

  group('isNewer', () {
    test('远端更新返回 true', () {
      expect(isNewer('1.2', '1.3'), isTrue);
      expect(isNewer('1.2', '1.2.1'), isTrue);
    });
    test('相同或更旧返回 false', () {
      expect(isNewer('1.2', '1.2'), isFalse);
      expect(isNewer('1.2', '1.1'), isFalse);
    });
  });

  group('UpdateInfo.tryParse', () {
    test('解析标准字段', () {
      final info = UpdateInfo.tryParse(
        '{"version":"1.3.0","url":"https://x/setup.exe","notes":"修复若干"}',
      );
      expect(info, isNotNull);
      expect(info!.version, '1.3.0');
      expect(info.url, 'https://x/setup.exe');
      expect(info.notes, '修复若干');
    });
    test('解析 portableUrl 字段与 portable 别名', () {
      final info = UpdateInfo.tryParse(
        '{"version":"1.4.0","portableUrl":"https://pan.quark.cn/s/portable"}',
      );
      expect(info!.portableUrl, 'https://pan.quark.cn/s/portable');
      final alias = UpdateInfo.tryParse(
        '{"version":"1.4.0","portable":"https://x/portable.zip"}',
      );
      expect(alias!.portableUrl, 'https://x/portable.zip');
    });
    test('没有 portableUrl 时字段为空（由 UI 回退内置常量）', () {
      final info = UpdateInfo.tryParse('{"version":"1.4.0"}');
      expect(info!.portableUrl, isEmpty);
    });
    test('兼容 tag/download/changelog 别名', () {
      final info = UpdateInfo.tryParse(
        '{"tag":"v2.0","download":"https://x","changelog":"新功能"}',
      );
      expect(info!.version, 'v2.0');
      expect(info.url, 'https://x');
      expect(info.notes, '新功能');
    });
    test('解析 sha256 字段与 hash 别名', () {
      final info = UpdateInfo.tryParse(
        '{"version":"3.0.0","sha256":"ABC123"}',
      );
      expect(info!.sha256, 'ABC123');
      final alias = UpdateInfo.tryParse(
        '{"version":"3.0.0","hash":"def456"}',
      );
      expect(alias!.sha256, 'def456');
    });
    test('缺 sha256 时为空串（兼容旧 version.json）', () {
      final info = UpdateInfo.tryParse('{"version":"1.0.0"}');
      expect(info!.sha256, '');
    });
    test('缺 version 或非法 JSON 返回 null', () {
      expect(UpdateInfo.tryParse('{"url":"https://x"}'), isNull);
      expect(UpdateInfo.tryParse('not json'), isNull);
      expect(UpdateInfo.tryParse('[]'), isNull);
    });
    test('解析 directUrl 字段与 installerUrl / exeUrl 别名', () {
      final info = UpdateInfo.tryParse(
        '{"version":"1.0.0","directUrl":"https://x/setup.exe"}',
      );
      expect(info!.directUrl, 'https://x/setup.exe');
      expect(
        UpdateInfo.tryParse(
          '{"version":"1.0.0","installerUrl":"https://x/a.exe"}',
        )!.directUrl,
        'https://x/a.exe',
      );
      expect(
        UpdateInfo.tryParse(
          '{"version":"1.0.0","exeUrl":"https://x/b.exe"}',
        )!.directUrl,
        'https://x/b.exe',
      );
      expect(UpdateInfo.tryParse('{"version":"1.0.0"}')!.directUrl, isEmpty);
    });
  });

  group('installerDownloadUrl 自动更新直链推导', () {
    test('directUrl 优先，且忽略非 http(s) 的非法值', () {
      final info = UpdateInfo(
        version: '1.0.0',
        url: 'https://pan.quark.cn/s/abc',
        directUrl: 'https://github.com/pcypan/mc-workshop/releases/download/v1.0.0/a.exe',
      );
      expect(info.installerDownloadUrl, info.directUrl);

      final bad = UpdateInfo(
        version: '1.0.0',
        directUrl: 'file:///C:/evil.exe',
        url: 'https://x/setup.exe',
      );
      expect(bad.installerDownloadUrl, 'https://x/setup.exe');
    });

    test('url 本身是 exe 直链时直接用', () {
      final info = UpdateInfo(
        version: '1.0.0',
        url: 'https://cdn.example.com/MC汉化启动器_Setup_v1.0.0.exe?sign=1#frag',
      );
      expect(info.installerDownloadUrl, startsWith('https://cdn.example.com/'));
      expect(info.installerDownloadUrl, contains('.exe'));
      // 带签名参数的直链必须原样保留，否则下载会被拒。
      expect(info.installerDownloadUrl, contains('sign=1'));
    });

    test('GitHub Release 标签页自动构造本机附件直链', () {
      final info = UpdateInfo(
        version: '1.6.7',
        url: 'https://github.com/pcypan/mc-workshop/releases/tag/v1.6.7',
      );
      expect(
        info.installerDownloadUrl,
        'https://github.com/pcypan/mc-workshop/releases/download/'
        'v1.6.7/MCWorkshop_Setup_v1.6.7.exe',
      );
      // 标签页带 v 前缀或查询串也能推导，版本号取标签里的数字。
      final v = UpdateInfo(
        version: '2.0.0',
        url: 'https://github.com/owner/repo/releases/tag/v2.0.0?x=1',
      );
      expect(
        v.installerDownloadUrl,
        'https://github.com/owner/repo/releases/download/'
        'v2.0.0/MCWorkshop_Setup_v2.0.0.exe',
      );
    });

    test('解析 directUrlFallback 与 fallbackUrl 别名', () {
      final info = UpdateInfo.tryParse(
        '{"version":"1.0.0","directUrlFallback":"https://x/b.exe"}',
      );
      expect(info!.directUrlFallback, 'https://x/b.exe');
      final alias = UpdateInfo.tryParse(
        '{"version":"1.0.0","fallbackUrl":"https://y/c.exe"}',
      );
      expect(alias!.directUrlFallback, 'https://y/c.exe');
      expect(
        UpdateInfo.tryParse('{"version":"1.0.0"}')!.directUrlFallback,
        isEmpty,
      );
    });

    test('installerDownloadUrls 主源优先，跳过非法与重复的备用源', () {
      final info = UpdateInfo(
        version: '1.0.0',
        directUrl: 'https://x/setup.exe',
        directUrlFallback: 'file:///C:/evil.exe',
      );
      expect(info.installerDownloadUrls, ['https://x/setup.exe']);

      final two = UpdateInfo(
        version: '1.0.0',
        directUrl: 'https://x/setup.exe',
        directUrlFallback: 'https://y/setup.exe',
      );
      expect(two.installerDownloadUrls, [
        'https://x/setup.exe',
        'https://y/setup.exe',
      ]);

      final dup = UpdateInfo(
        version: '1.0.0',
        directUrl: 'https://x/setup.exe',
        directUrlFallback: 'https://x/setup.exe',
      );
      expect(dup.installerDownloadUrls, ['https://x/setup.exe']);
    });

    test('夸克分享页等非直链返回空串（交给手动下载）', () {
      final info = UpdateInfo(
        version: '1.0.0',
        url: 'https://pan.quark.cn/s/4fd6c99d415d',
      );
      expect(info.installerDownloadUrl, isEmpty);
      expect(UpdateInfo(version: '1.0.0').installerDownloadUrl, isEmpty);
    });
  });

  group('checkForUpdateWithFallback 多源检查', () {
    test('主源失败时回退到备源', () async {
      final called = <String>[];
      final info = await checkForUpdateWithFallback(
        'https://primary/version.json',
        '1.0.0',
        fallbacks: const ['https://backup/version.json'],
        fetch: (url, {Duration timeout = const Duration(seconds: 20)}) async {
          called.add(url);
          if (url.contains('primary')) throw StateError('primary down');
          return '{"version":"1.1.0"}';
        },
      );
      expect(info, isNotNull);
      expect(info!.version, '1.1.0');
      expect(called, [
        'https://primary/version.json',
        'https://backup/version.json',
      ]);
    });

    test('主源返回「已是最新」时继续查备源，避免 CDN 旧缓存漏更新', () async {
      final called = <String>[];
      final info = await checkForUpdateWithFallback(
        'https://primary/version.json',
        '1.0.0',
        fallbacks: const ['https://backup/version.json'],
        fetch: (url, {Duration timeout = const Duration(seconds: 20)}) async {
          called.add(url);
          // 主源是旧 CDN 缓存，备源才是真版本。
          return url.contains('primary')
              ? '{"version":"1.0.0"}'
              : '{"version":"1.1.0"}';
        },
      );
      expect(info, isNotNull);
      expect(info!.version, '1.1.0');
      expect(called, [
        'https://primary/version.json',
        'https://backup/version.json',
      ]);
    });

    test('所有源都返回「已是最新」时返回 null', () async {
      final called = <String>[];
      final info = await checkForUpdateWithFallback(
        'https://primary/version.json',
        '1.0.0',
        fallbacks: const ['https://backup/version.json'],
        fetch: (url, {Duration timeout = const Duration(seconds: 20)}) async {
          called.add(url);
          return '{"version":"1.0.0"}';
        },
      );
      expect(info, isNull);
      expect(called, [
        'https://primary/version.json',
        'https://backup/version.json',
      ]);
    });

    test('所有地址失败时抛出汇总异常', () async {
      try {
        await checkForUpdateWithFallback(
          'https://a/version.json',
          '1.0.0',
          fallbacks: const ['https://b/version.json'],
          fetch: (url, {Duration timeout = const Duration(seconds: 20)}) async => throw StateError('down'),
        );
        fail('应当抛出异常');
      } catch (e) {
        expect(e.toString(), contains('所有更新地址均不可用'));
        expect(e.toString(), contains('https://a/version.json'));
        expect(e.toString(), contains('https://b/version.json'));
      }
    });

    test('不注入 fetch 时走默认 fetchVersionJson，不再参数签名错配', () async {
      // 线上「检查升级」正是这条路径。此前 fetch 声明为位置参数
      // Function(String, Duration)，而 fetchVersionJson 是命名参数
      // {Duration timeout}，默认调用必然 NoSuchMethodError。
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() async {
        await server.close(force: true);
      });
      server.listen((req) async {
        req.response
          ..headers.contentType = ContentType.json
          ..write('{"version":"9.9.9"}');
        await req.response.close();
      });

      final url = 'http://127.0.0.1:${server.port}/version.json';
      final info = await checkForUpdateWithFallback(
        url,
        '1.0.0',
        fallbacks: const [],
      );
      expect(info, isNotNull);
      expect(info!.version, '9.9.9');
    });
  });

  group('sha256File / verifyInstallerSha256', () {
    late Directory tmp;
    setUp(() => tmp = Directory.systemTemp.createTempSync('sha_test_'));
    tearDown(() => tmp.deleteSync(recursive: true));

    test('已知内容的文件哈希正确（空串 / 字符串）', () async {
      final empty = File('${tmp.path}/empty.bin')..writeAsBytesSync([]);
      expect(
        await sha256File(empty.path),
        'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855',
      );
      final abc = File('${tmp.path}/abc.bin')..writeAsStringSync('abc');
      expect(
        await sha256File(abc.path),
        'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad',
      );
    });

    test('校验一致（忽略大小写与空白）/ 不一致 / 无基准', () async {
      final f = File('${tmp.path}/x.bin')..writeAsStringSync('abc');
      const digest = 'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad';
      expect(
        await verifyInstallerSha256(f.path, '  ${digest.toUpperCase()}  '),
        Sha256CheckResult.ok,
      );
      expect(
        await verifyInstallerSha256(f.path, '0' * 64),
        Sha256CheckResult.mismatch,
      );
      expect(
        await verifyInstallerSha256(f.path, ''),
        Sha256CheckResult.noBaseline,
      );
    });
  });

  group('fetchVersionJson URL scheme 守卫', () {
    test('拒绝非 http/https 协议，防止读本地文件', () async {
      for (final bad in [
        'file:///C:/Windows/win.ini',
        'data:text/plain,{}',
        'ftp://example.com/version.json',
        '',
      ]) {
        try {
          await fetchVersionJson(bad);
          fail('应拒绝协议: $bad');
        } on FormatException catch (e) {
          expect(e.toString(), contains('http/https'));
        }
      }
    });
  });
}
