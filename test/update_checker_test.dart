import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/update_checker.dart';

void main() {
  group('内置下载页地址', () {
    test('默认下载链接已配置为有效的夸克分享地址', () {
      expect(kDefaultDownloadUrl, isNotEmpty);
      expect(kDefaultDownloadUrl, startsWith('https://pan.quark.cn/s/'));
    });
    test('便携版下载链接已配置且为有效地址', () {
      expect(kPortableDownloadUrl, isNotEmpty);
      expect(kPortableDownloadUrl, startsWith('https://'));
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
