/// 更新包下载的源竞速 / 多源 / 跨源续传行为。
///
/// 真实网络不下在这里：注入 probe 与 downloadAll，只验证「排序 → 交给多源下载器
/// → 校验 → 启动安装」这条链路的决策与参数传递。
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/auto_updater.dart';
import 'package:mc_localizer_flutter/core/update_checker.dart';

void main() {
  late Directory tmp;
  late String saveDir;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('auto_update_race_');
    saveDir = '${tmp.path}${Platform.pathSeparator}updates';
  });
  tearDown(() {
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  });

  const ghRaw =
      'https://github.com/pcypan/mc-workshop/releases/download/v1.0.0/'
      'MCWorkshop_Setup_v1.0.0.exe';
  const ghProxy = 'https://gh-proxy.com/$ghRaw';
  const ghFast = 'https://ghfast.top/$ghRaw';

  UpdateInfo infoWith({String sha256 = 'deadbeef', String fallback = ghRaw}) =>
      UpdateInfo(
        version: '1.0.0',
        url: 'https://pan.quark.cn/s/abc',
        directUrl: ghProxy,
        directUrlFallback: fallback,
        sha256: sha256,
      );

  test('清单只写一条镜像链接，也能展开出多个候选源', () {
    // 官方直链实测几乎不可用，必须排在所有镜像之后兜底。
    expect(infoWith().installerDownloadUrls, [ghProxy, ghFast, ghRaw]);
  });

  test('备用直链是另一个镜像时，去重且顺序稳定', () {
    final urls = infoWith(fallback: ghFast).installerDownloadUrls;
    expect(urls, [ghProxy, ghFast, ghRaw]);
    expect(urls.toSet().length, urls.length);
  });

  test('竞速排序结果被采用：慢的源排到后面', () async {
    List<String>? seen;
    var resume = false;
    final updater = AutoUpdater(
      probe: (urls) async => urls.reversed.toList(),
      downloadAll:
          (
            urls,
            outPath, {
            progressCb,
            guardRoot,
            allowCrossSourceResume = false,
          }) async {
            seen = List<String>.from(urls);
            resume = allowCrossSourceResume;
            File(outPath).writeAsBytesSync([1, 2, 3]);
            progressCb?.call(3, 3);
            return 3;
          },
      verify: (path, expected) async => Sha256CheckResult.ok,
      launch: (path) async {},
    );

    final result = await updater.run(info: infoWith(), saveDir: saveDir);

    expect(result.ok, isTrue);
    expect(seen, [ghRaw, ghFast, ghProxy]);
    expect(resume, isTrue, reason: '有官方 SHA256 兜底，应允许跨源续传');
  });

  test('没有官方 SHA256 时不开启跨源续传', () async {
    var resume = true;
    final updater = AutoUpdater(
      probe: (urls) async => urls,
      downloadAll:
          (
            urls,
            outPath, {
            progressCb,
            guardRoot,
            allowCrossSourceResume = false,
          }) async {
            resume = allowCrossSourceResume;
            File(outPath).writeAsBytesSync([1]);
            return 1;
          },
      verify: (path, expected) async => Sha256CheckResult.noBaseline,
      launch: (path) async {},
    );

    final result = await updater.run(
      info: infoWith(sha256: ''),
      saveDir: saveDir,
    );

    expect(result.ok, isTrue);
    expect(resume, isFalse, reason: '无哈希兜底时跨源拼包可能得到坏文件');
  });

  test('探测器塞进未知地址时被忽略，仍按清单顺序下载', () async {
    List<String>? seen;
    final updater = AutoUpdater(
      probe: (urls) async => ['https://evil.example.com/x.exe', ...urls],
      downloadAll:
          (
            urls,
            outPath, {
            progressCb,
            guardRoot,
            allowCrossSourceResume = false,
          }) async {
            seen = List<String>.from(urls);
            File(outPath).writeAsBytesSync([1]);
            return 1;
          },
      verify: (path, expected) async => Sha256CheckResult.ok,
      launch: (path) async {},
    );

    await updater.run(info: infoWith(), saveDir: saveDir);

    expect(seen, [ghProxy, ghFast, ghRaw]);
    expect(seen, isNot(contains('https://evil.example.com/x.exe')));
  });

  test('探测抛异常时退回清单顺序，不影响下载', () async {
    List<String>? seen;
    final updater = AutoUpdater(
      probe: (urls) async => throw StateError('probe boom'),
      downloadAll:
          (
            urls,
            outPath, {
            progressCb,
            guardRoot,
            allowCrossSourceResume = false,
          }) async {
            seen = List<String>.from(urls);
            File(outPath).writeAsBytesSync([1]);
            return 1;
          },
      verify: (path, expected) async => Sha256CheckResult.ok,
      launch: (path) async {},
    );

    final result = await updater.run(info: infoWith(), saveDir: saveDir);

    expect(result.ok, isTrue);
    expect(seen, [ghProxy, ghFast, ghRaw]);
  });

  test('只有单源时不探测，直接下载', () async {
    var probes = 0;
    final updater = AutoUpdater(
      probe: (urls) async {
        probes++;
        return urls;
      },
      downloadAll:
          (
            urls,
            outPath, {
            progressCb,
            guardRoot,
            allowCrossSourceResume = false,
          }) async {
            File(outPath).writeAsBytesSync([1]);
            return 1;
          },
      verify: (path, expected) async => Sha256CheckResult.ok,
      launch: (path) async {},
    );

    await updater.run(
      info: UpdateInfo(
        version: '1.0.0',
        directUrl: 'https://example.com/setup.exe',
        sha256: 'x',
      ),
      saveDir: saveDir,
    );

    expect(probes, 0);
  });

  test('多源全部失败时提示里列出试过的域名', () async {
    final updater = AutoUpdater(
      probe: (urls) async => urls,
      downloadAll:
          (
            urls,
            outPath, {
            progressCb,
            guardRoot,
            allowCrossSourceResume = false,
          }) async {
            throw const SocketException('all down');
          },
      verify: (path, expected) async => Sha256CheckResult.ok,
      launch: (path) async {},
    );

    final result = await updater.run(info: infoWith(), saveDir: saveDir);

    expect(result.ok, isFalse);
    expect(result.message, contains('3 个源'));
    expect(result.message, contains('gh-proxy.com'));
    expect(result.message, contains('ghfast.top'));
    expect(result.message, contains('github.com'));
    expect(result.message, contains('打开下载页'));
  });

  test('注入单源下载器时仍走逐个源的老路径', () async {
    final tried = <String>[];
    var multiCalled = false;
    final updater = AutoUpdater(
      download: (url, outPath, {progressCb, guardRoot}) async {
        tried.add(url);
        if (tried.length == 1) throw StateError('first down');
        File(outPath).writeAsBytesSync([1]);
        return 1;
      },
      downloadAll:
          (
            urls,
            outPath, {
            progressCb,
            guardRoot,
            allowCrossSourceResume = false,
          }) async {
            multiCalled = true;
            return 0;
          },
      verify: (path, expected) async => Sha256CheckResult.ok,
      launch: (path) async {},
    );

    final result = await updater.run(info: infoWith(), saveDir: saveDir);

    expect(result.ok, isTrue);
    expect(multiCalled, isFalse);
    expect(tried, [ghProxy, ghFast]);
  });

  test('竞速按实测吞吐量排序：首包更快但持续很慢的源不应排前面', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() async => server.close(force: true));
    const sampleBytes = 256 * 1024;
    server.listen((req) async {
      final resp = req.response;
      try {
        resp.headers.contentLength = sampleBytes;
        if (req.uri.path == '/slow') {
          // 立刻返回首包，但后续约 10 KB/s 慢慢滴。
          final sw = Stopwatch()..start();
          var sent = 0;
          while (sent < sampleBytes &&
              sw.elapsed < const Duration(seconds: 3)) {
            resp.add(List<int>.filled(1024, 0));
            await resp.flush();
            sent += 1024;
            await Future<void>.delayed(const Duration(milliseconds: 100));
          }
        } else {
          // 首包故意晚 300ms，但随后 256 KB 瞬间写完。
          await Future<void>.delayed(const Duration(milliseconds: 300));
          resp.add(List<int>.filled(sampleBytes, 0));
        }
        await resp.close();
      } catch (_) {
        // 客户端测完会主动断开，慢源循环写入的异常忽略。
      }
    });
    final base = 'http://${server.address.address}:${server.port}';
    final order = await AutoUpdater.probeSourceOrder([
      '$base/slow',
      '$base/fast',
    ]);
    expect(order, ['$base/fast', '$base/slow']);
  });
}
