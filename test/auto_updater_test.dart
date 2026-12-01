import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/auto_updater.dart';
import 'package:mc_localizer_flutter/core/update_checker.dart';

void main() {
  late Directory tmp;
  late String saveDir;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('auto_update_test_');
    saveDir = '${tmp.path}${Platform.pathSeparator}updates';
  });
  tearDown(() {
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  });

  UpdateInfo infoWith({
    String version = '1.6.7',
    String directUrl = 'https://example.com/setup.exe',
    String sha256 = 'abc123',
    String fallbackUrl = '',
  }) =>
      UpdateInfo(
        version: version,
        url: 'https://pan.quark.cn/s/abc',
        directUrl: directUrl,
        directUrlFallback: fallbackUrl,
        sha256: sha256,
      );

  test('safeVersion 把远端版本号收敛成安全文件名片段', () {
    expect(AutoUpdater.safeVersion('1.6.7'), '1.6.7');
    expect(AutoUpdater.safeVersion('v2.0.1-beta'), '2.0.1');
    final evil = AutoUpdater.safeVersion('../../evil');
    expect(evil, isNot(contains('/')));
    expect(evil, isNot(contains('\\')));
    expect(AutoUpdater.safeVersion('abc'), 'latest');
  });

  test('没有直链时直接失败，不下载也不启动安装', () async {
    final downloaded = <String>[];
    final launched = <String>[];
    final updater = AutoUpdater(
      download: (url, outPath,
          {progressCb, guardRoot}) async {
        downloaded.add(url);
        return 0;
      },
      verify: (path, expected) async => Sha256CheckResult.ok,
      launch: (path) async => launched.add(path),
    );

    final result = await updater.run(
      info: infoWith(directUrl: ''),
      saveDir: saveDir,
    );

    expect(result.ok, isFalse);
    expect(result.step, AutoUpdateStep.failed);
    expect(result.message, contains('未提供安装包直链'));
    expect(downloaded, isEmpty);
    expect(launched, isEmpty);
  });

  test('下载失败时返回失败结果', () async {
    final updater = AutoUpdater(
      download: (url, outPath,
          {progressCb, guardRoot}) async {
        throw const SocketException('network down');
      },
      verify: (path, expected) async => Sha256CheckResult.ok,
      launch: (path) async {},
    );

    final result = await updater.run(info: infoWith(), saveDir: saveDir);

    expect(result.ok, isFalse);
    expect(result.message, contains('下载新版本失败'));
    expect(result.message, contains('打开下载页'));
  });

  test('主直链失败时自动回退到备用直链', () async {
    final urls = <String>[];
    final updater = AutoUpdater(
      download: (url, outPath,
          {progressCb, guardRoot}) async {
        urls.add(url);
        if (urls.length == 1) throw StateError('primary down');
        File(outPath).writeAsBytesSync([1]);
        return 1;
      },
      verify: (path, expected) async => Sha256CheckResult.ok,
      launch: (path) async {},
    );

    final result = await updater.run(
      info: infoWith(fallbackUrl: 'https://backup.example.com/setup.exe'),
      saveDir: saveDir,
    );

    expect(result.ok, isTrue);
    expect(urls, [
      'https://example.com/setup.exe',
      'https://backup.example.com/setup.exe',
    ]);
  });

  test('所有直链都失败时汇总错误并提示手动下载', () async {
    final updater = AutoUpdater(
      download: (url, outPath,
          {progressCb, guardRoot}) async {
        throw StateError('down');
      },
      verify: (path, expected) async => Sha256CheckResult.ok,
      launch: (path) async {},
    );

    final result = await updater.run(
      info: infoWith(fallbackUrl: 'https://backup.example.com/setup.exe'),
      saveDir: saveDir,
    );

    expect(result.ok, isFalse);
    expect(result.message, contains('https://example.com/setup.exe'));
    expect(result.message, contains('https://backup.example.com/setup.exe'));
  });

  test('哈希不匹配时删除已下载文件且不启动安装', () async {
    final launched = <String>[];
    final updater = AutoUpdater(
      download: (url, outPath,
          {progressCb, guardRoot}) async {
        File(outPath).writeAsBytesSync([1, 2, 3]);
        return 3;
      },
      verify: (path, expected) async => Sha256CheckResult.mismatch,
      launch: (path) async => launched.add(path),
    );

    final result = await updater.run(info: infoWith(), saveDir: saveDir);

    expect(result.ok, isFalse);
    expect(result.message, contains('校验失败'));
    expect(launched, isEmpty);
    expect(
      File('$saveDir${Platform.pathSeparator}MCWorkshop_Setup_v1.6.7.exe')
          .existsSync(),
      isFalse,
    );
  });

  test('没有官方哈希时仍可安装（noBaseline 不阻断）', () async {
    final launched = <String>[];
    final updater = AutoUpdater(
      download: (url, outPath,
          {progressCb, guardRoot}) async {
        File(outPath).writeAsBytesSync([1]);
        return 1;
      },
      verify: (path, expected) async => Sha256CheckResult.noBaseline,
      launch: (path) async => launched.add(path),
    );

    final result = await updater.run(
      info: infoWith(sha256: ''),
      saveDir: saveDir,
    );

    expect(result.ok, isTrue);
    expect(launched, hasLength(1));
  });

  test('成功路径：下载 → 校验 → 启动安装，进度按阶段回调', () async {
    final steps = <AutoUpdateStep>[];
    final seen = <String, String>{};
    final updater = AutoUpdater(
      download: (url, outPath,
          {progressCb, guardRoot}) async {
        expect(guardRoot, saveDir);
        seen['url'] = url;
        seen['path'] = outPath;
        File(outPath).writeAsBytesSync([1, 2, 3, 4]);
        progressCb?.call(2, 4);
        progressCb?.call(4, 4);
        return 4;
      },
      verify: (path, expected) async {
        seen['sha'] = expected;
        return Sha256CheckResult.ok;
      },
      launch: (path) async {
        seen['launch'] = path;
      },
    );

    final result = await updater.run(
      info: infoWith(),
      saveDir: saveDir,
      onProgress: (step, downloaded, total) => steps.add(step),
    );

    expect(result.ok, isTrue);
    expect(result.message, contains('启动安装程序'));
    expect(seen['url'], 'https://example.com/setup.exe');
    expect(
      seen['path'],
      '$saveDir${Platform.pathSeparator}MCWorkshop_Setup_v1.6.7.exe',
    );
    expect(seen['sha'], 'abc123');
    expect(seen['launch'], seen['path']);
    expect(steps.first, AutoUpdateStep.preparing);
    expect(steps, contains(AutoUpdateStep.downloading));
    expect(steps, contains(AutoUpdateStep.verifying));
    expect(steps.last, AutoUpdateStep.launching);
  });

  test('安装程序启动失败时保留已下载的安装包供手动运行', () async {
    final updater = AutoUpdater(
      download: (url, outPath,
          {progressCb, guardRoot}) async {
        File(outPath).writeAsBytesSync([1]);
        return 1;
      },
      verify: (path, expected) async => Sha256CheckResult.ok,
      launch: (path) async => throw StateError('powershell missing'),
    );

    final result = await updater.run(info: infoWith(), saveDir: saveDir);

    expect(result.ok, isFalse);
    expect(result.message, contains('启动安装程序失败'));
    expect(result.installerPath, isNotNull);
    expect(File(result.installerPath!).existsSync(), isTrue);
  });
}
