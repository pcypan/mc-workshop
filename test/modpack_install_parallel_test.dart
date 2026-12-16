/// 整合包安装提速回归：
/// - CurseForge 直链解析并发进行（不再逐个 await，300 个 Mod 的包从几分钟压到几十秒）
/// - 小文件闸门只对 CurseForge 官方 CDN 生效：Modrinth CDN / 镜像的小文件不再被
///   250ms 闸门压到 4 个/秒
library;

import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:mc_localizer_flutter/core/http_client.dart';
import 'package:mc_localizer_flutter/launcher/mod_center.dart';
import 'package:mc_localizer_flutter/launcher/net_engine.dart';

class _DelayedClient extends http.BaseClient {
  final Future<http.Response> Function(http.BaseRequest) handler;
  _DelayedClient(this.handler);

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final r = await handler(request);
    return http.StreamedResponse(
      Stream<List<int>>.fromIterable([r.bodyBytes]),
      r.statusCode,
      headers: r.headers,
    );
  }
}

void _writeZip(String path, Map<String, List<int>> entries) {
  final archive = Archive();
  entries.forEach((name, bytes) {
    archive.addFile(ArchiveFile(name, bytes.length, bytes));
  });
  File(path).writeAsBytesSync(ZipEncoder().encode(archive));
}

void main() {
  tearDown(resetHttpClientFactory);

  test('CurseForge 直链并发解析：多个 Mod 的解析请求同时在途', () async {
    final tmp = Directory.systemTemp.createTempSync('cf_parallel');
    addTearDown(() {
      try {
        tmp.deleteSync(recursive: true);
      } catch (_) {}
    });
    final mc = Directory('${tmp.path}${Platform.pathSeparator}mc')
      ..createSync(recursive: true);

    const apiDelay = Duration(milliseconds: 120);
    var inFlight = 0;
    var maxInFlight = 0;
    setHttpClientFactoryForTesting(() => _DelayedClient((req) async {
          final url = req.url.toString();
          if (url.contains('/v1/mods/')) {
            inFlight++;
            if (inFlight > maxInFlight) maxInFlight = inFlight;
            await Future<void>.delayed(apiDelay);
            inFlight--;
            final fid = req.url.pathSegments.last;
            return http.Response(
              jsonEncode({
                'data': {
                  'downloadUrl': 'https://mod.mcimirror.top/files/dl/$fid.jar',
                  'fileName': 'm$fid.jar',
                  'fileLength': 3,
                },
              }),
              200,
            );
          }
          if (req.method == 'HEAD') {
            return http.Response('', 200, headers: {'content-length': '3'});
          }
          return http.Response.bytes([1, 2, 3], 200,
              headers: {'content-length': '3'});
        }));

    const n = 8;
    final manifest = {
      'name': '并行包',
      'minecraft': {
        'version': '1.20.1',
        'modLoaders': [
          {'id': 'forge-47.2.0', 'primary': true},
        ],
      },
      'files': [
        for (var i = 0; i < n; i++)
          {'projectID': i + 1, 'fileID': 1000 + i, 'required': true},
      ],
      'overrides': 'overrides',
    };
    final pack = '${tmp.path}${Platform.pathSeparator}pack.zip';
    _writeZip(pack, {'manifest.json': utf8.encode(jsonEncode(manifest))});

    final sw = Stopwatch()..start();
    final (count, name) =
        await installModpack(pack, mc.path, requireVersion: false);
    sw.stop();

    expect(name, '并行包');
    expect(count, n);
    expect(maxInFlight, greaterThanOrEqualTo(4),
        reason: '直链解析应并发进行，而不是逐个 await 等上一次返回');
    // 串行需要 8 × 120ms = 960ms；并发只要一档延迟（留足 CI 抖动余量）。
    expect(sw.elapsedMilliseconds, lessThan(900),
        reason: '8 个串行解析要 960ms，并发应明显更短');
  });

  test('CurseForge 官方 CDN 的小文件仍过闸门（串行排队）', () async {
    final tmp = Directory.systemTemp.createTempSync('gate_cf');
    addTearDown(() {
      try {
        tmp.deleteSync(recursive: true);
      } catch (_) {}
    });

    final starts = <int>[];
    final sw = Stopwatch();
    var getInFlight = 0;
    var maxGetInFlight = 0;
    setHttpClientFactoryForTesting(() => _DelayedClient((req) async {
          if (req.method == 'HEAD') {
            return http.Response('', 200, headers: {'content-length': '3'});
          }
          starts.add(sw.elapsedMilliseconds);
          getInFlight++;
          if (getInFlight > maxGetInFlight) maxGetInFlight = getInFlight;
          await Future<void>.delayed(const Duration(milliseconds: 30));
          getInFlight--;
          return http.Response.bytes([1, 2, 3], 200,
              headers: {'content-length': '3'});
        }));

    const n = 4;
    final files = [
      for (var i = 0; i < n; i++)
        NetFile(
          ['https://edge.forgecdn.net/files/$i/f$i.jar'],
          '${tmp.path}${Platform.pathSeparator}cf$i.jar',
          checker: FileChecker(actualSize: 3),
        ),
    ];
    sw.start();
    final task = NetTask(files);
    await task.run(concurrency: 4);
    sw.stop();

    expect(task.failed, 0);
    expect(maxGetInFlight, 1,
        reason: 'CF 官方 CDN 小文件应按 250ms 闸门串行，不能 4 路齐发');
    starts.sort();
    // 4 个文件首尾相隔 3 × 250ms = 750ms（留余量）。
    expect(starts.last - starts.first, greaterThanOrEqualTo(600),
        reason: '同时发起的 4 个 CF 小文件应被均匀排到 250ms 间隔之后');
  });

  test('镜像首源小文件不排队；镜像失败回退官方 CDN 时仍过闸门', () async {
    final tmp = Directory.systemTemp.createTempSync('gate_fallback');
    addTearDown(() {
      try {
        tmp.deleteSync(recursive: true);
      } catch (_) {}
    });

    // 镜像请求全部 404，强制回退到官方 CDN 第二源。
    final forgeStarts = <int>[];
    final sw = Stopwatch();
    var forgeInFlight = 0;
    var maxForgeInFlight = 0;
    setHttpClientFactoryForTesting(() => _DelayedClient((req) async {
          final host = req.url.host;
          if (host == 'mod.mcimirror.top') {
            return http.Response('', 404);
          }
          if (req.method == 'HEAD') {
            return http.Response('', 200, headers: {'content-length': '3'});
          }
          forgeStarts.add(sw.elapsedMilliseconds);
          forgeInFlight++;
          if (forgeInFlight > maxForgeInFlight) {
            maxForgeInFlight = forgeInFlight;
          }
          await Future<void>.delayed(const Duration(milliseconds: 20));
          forgeInFlight--;
          return http.Response.bytes([1, 2, 3], 200,
              headers: {'content-length': '3'});
        }));

    const n = 4;
    final files = [
      for (var i = 0; i < n; i++)
        NetFile(
          [
            'https://mod.mcimirror.top/files/f$i.jar',
            'https://edge.forgecdn.net/files/$i/f$i.jar',
          ],
          '${tmp.path}${Platform.pathSeparator}fb$i.jar',
          checker: FileChecker(actualSize: 3),
        ),
    ];
    sw.start();
    final task = NetTask(files);
    await task.run(concurrency: 4);
    sw.stop();

    expect(task.failed, 0);
    expect(maxForgeInFlight, 1,
        reason: '镜像失败回退官方 CDN 的尝试也必须过闸门，否则并发回退会突发');
    forgeStarts.sort();
    expect(forgeStarts.last - forgeStarts.first, greaterThanOrEqualTo(600),
        reason: '回退到 edge.forgecdn.net 的请求应被排到 250ms 间隔之后');
  });

  test('镜像首源成功时小文件不排队（即使 URL 参数里带 curseforge.com 字样）', () async {
    final tmp = Directory.systemTemp.createTempSync('gate_mirror');
    addTearDown(() {
      try {
        tmp.deleteSync(recursive: true);
      } catch (_) {}
    });

    var inFlight = 0;
    var maxInFlight = 0;
    setHttpClientFactoryForTesting(() => _DelayedClient((req) async {
          if (req.method == 'HEAD') {
            return http.Response('', 200, headers: {'content-length': '3'});
          }
          inFlight++;
          if (inFlight > maxInFlight) maxInFlight = inFlight;
          await Future<void>.delayed(const Duration(milliseconds: 80));
          inFlight--;
          return http.Response.bytes([1, 2, 3], 200,
              headers: {'content-length': '3'});
        }));

    const n = 6;
    final files = [
      for (var i = 0; i < n; i++)
        NetFile(
          ['https://mod.mcimirror.top/files/f$i.jar?from=curseforge.com'],
          '${tmp.path}${Platform.pathSeparator}m$i.jar',
          checker: FileChecker(actualSize: 3),
        ),
    ];
    final sw = Stopwatch()..start();
    final task = NetTask(files);
    await task.run(concurrency: 6);
    sw.stop();

    expect(task.failed, 0);
    expect(maxInFlight, greaterThanOrEqualTo(4),
        reason: '按 host 判定而非 contains：镜像小文件不应被误判成 CF 官方源');
    expect(sw.elapsedMilliseconds, lessThan(600));
  });

  test('小文件闸门只对 CurseForge 官方 CDN 生效：Modrinth 小文件不排队', () async {
    final tmp = Directory.systemTemp.createTempSync('gate_modrinth');
    addTearDown(() {
      try {
        tmp.deleteSync(recursive: true);
      } catch (_) {}
    });

    var inFlight = 0;
    var maxInFlight = 0;
    setHttpClientFactoryForTesting(() => _DelayedClient((req) async {
          if (req.method == 'HEAD') {
            return http.Response('', 200, headers: {'content-length': '3'});
          }
          inFlight++;
          if (inFlight > maxInFlight) maxInFlight = inFlight;
          await Future<void>.delayed(const Duration(milliseconds: 100));
          inFlight--;
          return http.Response.bytes([1, 2, 3], 200,
              headers: {'content-length': '3'});
        }));

    const n = 12;
    final files = [
      for (var i = 0; i < n; i++)
        NetFile(
          ['https://cdn.modrinth.com/data/proj/versions/$i/file.jar'],
          '${tmp.path}${Platform.pathSeparator}f$i.jar',
          checker: FileChecker(actualSize: 3),
        ),
    ];
    final sw = Stopwatch()..start();
    final task = NetTask(files);
    await task.run(concurrency: 12);
    sw.stop();

    expect(task.failed, 0);
    expect(maxInFlight, greaterThanOrEqualTo(8),
        reason: 'Modrinth CDN 的小文件不应被 CF 的 250ms 闸门串行化');
    // 过闸门要 11 × 250ms ≈ 2.75s；不排队时一档 100ms 就够。
    expect(sw.elapsedMilliseconds, lessThan(1200));
  });
}