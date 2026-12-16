/// 下载韧性三项回归测试：令牌桶限速 / BMCLAPI 403 熔断判定 / 同路径 single-flight。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/launcher/byte_token_bucket.dart';
import 'package:mc_localizer_flutter/launcher/download_coordinator.dart';
import 'package:mc_localizer_flutter/launcher/downloader.dart'
    show DownloadSource, fetchFile;
import 'package:mc_localizer_flutter/launcher/net_engine.dart';

void main() {
  group('ByteTokenBucket 令牌桶', () {
    test('初始满桶，小额消费不等待', () async {
      final b = ByteTokenBucket(capacity: 1000, refillPerSec: 1000);
      final sw = Stopwatch()..start();
      await b.take(500);
      sw.stop();
      expect(sw.elapsedMilliseconds, lessThan(50));
      // 查询瞬间令牌桶会按流逝时间补充几字节，允许小幅浮动。
      expect(b.availableTokens, lessThanOrEqualTo(520));
    });

    test('超额消费会等待补充', () async {
      final b = ByteTokenBucket(capacity: 100, refillPerSec: 10000);
      await b.take(100); // 抽空
      final sw = Stopwatch()..start();
      await b.take(100); // 需等 ~10ms
      sw.stop();
      expect(sw.elapsedMilliseconds, greaterThanOrEqualTo(5));
    });

    test('负值/零直接返回', () async {
      final b = ByteTokenBucket(capacity: 10, refillPerSec: 10);
      await b.take(0);
      await b.take(-5);
      expect(b.availableTokens, 10);
    });
  });

  group('BMCLAPI 403 判定', () {
    test('识别 bmclapi 域名与 403 错误', () {
      expect(isBmclapiUrl('https://bmclapi2.bangbang93.com/x'), isTrue);
      expect(isBmclapiUrl('https://piston-data.mojang.com/x'), isFalse);
      expect(isBmclapi403('https://bmclapi2.bangbang93.com/x', Exception('HTTP 403')), isTrue);
      expect(isBmclapi403('https://bmclapi2.bangbang93.com/x', Exception('HTTP 404')), isFalse);
      expect(isBmclapi403('https://piston-data.mojang.com/x', Exception('HTTP 403')), isFalse);
    });
  });

  group('DownloadCoordinator single-flight', () {
    test('同一路径只执行一次 job，后来者复用结果', () async {
      final c = DownloadCoordinator();
      var runs = 0;
      final gate = Completer<void>();

      Future<int> job() async {
        runs++;
        await gate.future;
        return 42;
      }

      final f1 = c.runExclusive('C:\\a\\b.jar', job);
      expect(c.isActive('C:/a/b.jar'), isTrue);
      // 换个大小写/分隔符也应命中同一路径。
      final f2 = c.runExclusive('c:/A/B.JAR', () async {
        runs++;
        return -1;
      });
      gate.complete();
      final r1 = await f1;
      final r2 = await f2;
      expect(r1, 42);
      expect(r2, 42);
      expect(runs, 1);
      expect(c.isActive('C:/a/b.jar'), isFalse);
    });

    test('不同路径并发互不阻塞', () async {
      final c = DownloadCoordinator();
      final gate = Completer<void>();
      final f1 = c.runExclusive('a', () async {
        await gate.future;
        return 1;
      });
      final f2 = c.runExclusive('b', () async => 2);
      expect(await f2, 2); // 不被 a 阻塞
      gate.complete();
      expect(await f1, 1);
    });

    test('job 抛错后登记被清理，可重试', () async {
      final c = DownloadCoordinator();
      await expectLater(
        c.runExclusive('x', () async => throw StateError('fail')),
        throwsStateError,
      );
      expect(c.isActive('x'), isFalse);
      expect(await c.runExclusive('x', () async => 7), 7);
    });
  });

  group('Mod 下载镜像源', () {
    test('CurseForge 三个 CDN 域名改写到国内镜像，原址兜底', () {
      for (final host in [
        'https://edge.forgecdn.net/files/1/2/a.jar',
        'https://media.forgecdn.net/files/3/4/b.jar',
        'https://mediafilez.forgecdn.net/files/5/6/c.jar',
      ]) {
        final srcs = DlSources.mod(host);
        expect(srcs.length, 2);
        expect(srcs.first, contains('mod.mcimirror.top'));
        expect(srcs.last, host);
      }
    });

    test('Modrinth CDN 无可靠国内镜像，保持原址单源', () {
      const url = 'https://cdn.modrinth.com/data/abc/versions/v1/jei.jar';
      expect(DlSources.mod(url), [url]);
    });

    test('forFile 按域名统一分发源规则', () {
      // CF CDN 镜像优先
      final cf = DlSources.forFile(
          'https://mediafilez.forgecdn.net/files/5/6/c.jar');
      expect(cf.first, 'https://mod.mcimirror.top/files/5/6/c.jar');
      expect(cf.last, 'https://mediafilez.forgecdn.net/files/5/6/c.jar');
      // Mojang 资源：官方优先
      final res = DlSources.forFile(
          'https://resources.download.minecraft.net/ab/abc123');
      expect(res.first, 'https://resources.download.minecraft.net/ab/abc123');
      expect(res.last, contains('bmclapi2.bangbang93.com/assets'));
      // 加载器 maven：BMCLAPI 优先、原址兜底
      const forgeMaven =
          'https://maven.minecraftforge.net/net/minecraftforge/forge/1.20.1-47.4.6/forge-1.20.1-47.4.6-installer.jar';
      expect(DlSources.forFile(forgeMaven).first, contains('/maven/'));
      expect(DlSources.forFile(forgeMaven).last, forgeMaven);
      // Modrinth CDN 直连
      const mr = 'https://cdn.modrinth.com/data/abc/versions/v1/jei.jar';
      expect(DlSources.forFile(mr), [mr]);
      // 空串
      expect(DlSources.forFile('  '), isEmpty);
    });

    test('forFile：Mojang 元数据走根路径镜像，不误带 /maven', () {
      // 回归：piston-meta / piston-data 曾被归到 library()，首个候选会变成
      // https://bmclapi2.bangbang93.com/maven/mc/game/version_manifest_v2.json
      // ——一条必然 404 的错路径，白白多花一次往返。
      const meta =
          'https://piston-meta.mojang.com/mc/game/version_manifest_v2.json';
      final metaSrcs = DlSources.forFile(meta);
      expect(metaSrcs.first, 'https://bmclapi2.bangbang93.com/mc/game/version_manifest_v2.json');
      expect(metaSrcs.first, isNot(contains('/maven')));
      expect(metaSrcs.last, meta);

      // piston-data 的对象文件同理走根路径。
      const obj = 'https://piston-data.mojang.com/v1/objects/ab/cd/client.jar';
      final objSrcs = DlSources.forFile(obj);
      expect(objSrcs.first, 'https://bmclapi2.bangbang93.com/v1/objects/ab/cd/client.jar');
      expect(objSrcs.last, obj);
    });

    test('forFile：piston-data 的 /assets/ 走资源镜像规则', () {
      const url =
          'https://piston-data.mojang.com/v1/packages/abc/assets/5.json';
      final srcs = DlSources.forFile(url);
      // 资源规则：官方优先，BMCLAPI /assets 兜底（而非 /maven）。
      expect(srcs.last, contains('bmclapi2.bangbang93.com/assets'));
      expect(srcs.last, isNot(contains('/maven')));
    });

    test('forFile：piston-data 上的 libraries 路径仍按库规则走', () {
      const url =
          'https://piston-data.mojang.com/libraries/net/minecraft/client/1.20.1/client-1.20.1.jar';
      final srcs = DlSources.forFile(url);
      expect(srcs.first, contains('/maven/'));
      expect(srcs.last, url);
    });
  });

  group('fetchFile 同路径协调', () {
    test('共用 coordinator 时同一目标路径只下载一次', () async {
      final gets = <String>[];
      final server = await HttpServer.bind('127.0.0.1', 0);
      addTearDown(() => server.close(force: true));
      final body = utf8.encode('shared-library-bytes');
      server.listen((req) async {
        await Future<void>.delayed(const Duration(milliseconds: 120));
        if (req.method == 'GET') gets.add(req.uri.path);
        req.response.headers.set('content-length', '${body.length}');
        req.response.add(body);
        await req.response.close();
      });
      final tmp = Directory.systemTemp.createTempSync('fetch_coord');
      addTearDown(() {
        try {
          tmp.deleteSync(recursive: true);
        } catch (_) {}
      });
      final out = '${tmp.path}${Platform.pathSeparator}lib.jar';
      final url = 'http://127.0.0.1:${server.port}/lib.jar';

      // 模拟 installVanilla 与 Forge 预取同时写同一个库文件。
      final coord = DownloadCoordinator();
      await Future.wait([
        fetchFile(const DownloadSource(), url, out, coordinator: coord),
        fetchFile(const DownloadSource(), url, out, coordinator: coord),
      ]);

      expect(File(out).readAsBytesSync(), body);
      // 只统计 GET（HEAD 是探测）：后来者要么复用前者结果、要么在前者
      // 落盘后走「已存在且校验通过」跳过路径，都不应再发一次 GET。
      expect(gets.length, 1, reason: '同路径应 single-flight，不重复下载');
    });
  });
}
