/// 整合包全新安装并行化回归：
/// - 原版下载（客户端/库/资源）与 Mod 下载/overrides 并行进行，总时长不再串行相加。
library;

import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:mc_localizer_flutter/core/http_client.dart';
import 'package:mc_localizer_flutter/launcher/selfcontained_modpack.dart';

class _MockClient extends http.BaseClient {
  final Future<http.Response> Function(http.BaseRequest) handler;
  _MockClient(this.handler);

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final r = await handler(request);
    return http.StreamedResponse(
      Stream<List<int>>.fromIterable([r.bodyBytes]),
      r.statusCode,
      headers: r.headers,
      contentLength: r.bodyBytes.length,
    );
  }
}

String _sha1(List<int> bytes) => sha1.convert(bytes).toString();

void main() {
  tearDown(resetHttpClientFactory);

  test('全新安装：Mod 下载与原版客户端下载并行，不再串行相加', () async {
    final tmp = Directory.systemTemp.createTempSync('selfcontained_parallel');
    addTearDown(() {
      try {
        tmp.deleteSync(recursive: true);
      } catch (_) {}
    });

    final clientBytes = List<int>.filled(2048, 7);
    final modBytes = List<int>.filled(4096, 9);
    final clientSha = _sha1(clientBytes);
    final indexJson = jsonEncode({'objects': <String, dynamic>{}});
    final indexBytes = utf8.encode(indexJson);
    final indexSha = _sha1(indexBytes);

    final versionJson = {
      'id': '1.20.1',
      'type': 'release',
      'mainClass': 'net.minecraft.client.main.Main',
      'assets': '5',
      'assetIndex': {
        'id': '5',
        'url': 'https://piston-meta.mojang.com/v1/packages/x/5.json',
        'size': indexBytes.length,
        'sha1': indexSha,
      },
      'downloads': {
        'client': {
          'url': 'https://piston-data.mojang.com/v1/objects/x/client.jar',
          'size': clientBytes.length,
          'sha1': clientSha,
        },
      },
      'libraries': <dynamic>[],
    };

    const slow = Duration(milliseconds: 500);
    // 两个下载任务各自延迟 500ms：串行至少 1000ms；并行时两段延迟区间重叠。
    // 用区间重叠而不是墙钟阈值断言，避免并发跑全量测试时机器慢被误判为串行。
    final probe = Stopwatch()..start();
    int? clientStart, clientEnd, modStart, modEnd;
    setHttpClientFactoryForTesting(() => _MockClient((req) async {
          final url = req.url.toString();
          if (req.method == 'HEAD') {
            final len = url.contains('client.jar')
                ? clientBytes.length
                : url.contains('m100.jar')
                    ? modBytes.length
                    : 0;
            return http.Response('', 200,
                headers: {'content-length': '$len'});
          }
          if (url.contains('version_manifest_v2.json')) {
            return http.Response(
              jsonEncode({
                'versions': [
                  {
                    'id': '1.20.1',
                    'type': 'release',
                    'url':
                        'https://piston-meta.mojang.com/v1/packages/x/1.20.1.json',
                    'releaseTime': '2023-06-12T13:25:51+08:00',
                  },
                ],
              }),
              200,
            );
          }
          if (url.endsWith('1.20.1.json')) {
            return http.Response(jsonEncode(versionJson), 200);
          }
          if (url.endsWith('5.json')) {
            return http.Response.bytes(indexBytes, 200);
          }
          if (url.contains('client.jar')) {
            clientStart = probe.elapsedMilliseconds;
            await Future<void>.delayed(slow);
            clientEnd = probe.elapsedMilliseconds;
            return http.Response.bytes(clientBytes, 200,
                headers: {'content-length': '${clientBytes.length}'});
          }
          if (url.contains('/v1/mods/')) {
            return http.Response(
              jsonEncode({
                'data': {
                  'downloadUrl': 'https://edge.forgecdn.net/files/1/100/m100.jar',
                  'fileName': 'm100.jar',
                  'fileLength': modBytes.length,
                },
              }),
              200,
            );
          }
          if (url.contains('m100.jar')) {
            modStart = probe.elapsedMilliseconds;
            await Future<void>.delayed(slow);
            modEnd = probe.elapsedMilliseconds;
            return http.Response.bytes(modBytes, 200,
                headers: {'content-length': '${modBytes.length}'});
          }
          if (req.method == 'HEAD') {
            return http.Response('', 200,
                headers: {'content-length': '${modBytes.length}'});
          }
          return http.Response('not found: $url', 404);
        }));

    final pack = '${tmp.path}${Platform.pathSeparator}pack.zip';
    final archive = Archive()
      ..addFile(ArchiveFile.bytes(
        'manifest.json',
        utf8.encode(jsonEncode({
          'name': '并行包',
          'minecraft': {'version': '1.20.1', 'modLoaders': <dynamic>[]},
          'files': [
            {'projectID': 1, 'fileID': 100, 'required': true},
          ],
          'overrides': 'overrides',
        })),
      ));
    File(pack).writeAsBytesSync(ZipEncoder().encode(archive));

    final installRoot = Directory('${tmp.path}${Platform.pathSeparator}out')
      ..createSync(recursive: true);
    final result = await installSelfContainedModpack(
      pack,
      installRoot.path,
      searchRoots: const [],
    );

    expect(result.fileCount, 1);
    final cs = clientStart;
    final ce = clientEnd;
    final ms = modStart;
    final me = modEnd;
    if (cs == null || ce == null || ms == null || me == null) {
      throw StateError(
        '两个 500ms 延迟都应实际发生：client=[$cs,$ce] mod=[$ms,$me]',
      );
    }
    final overlapStart = cs > ms ? cs : ms;
    final overlapEnd = ce < me ? ce : me;
    expect(
      overlapEnd - overlapStart,
      greaterThan(100),
      reason: '原版客户端与 Mod 下载应并行：'
          'client=[$cs,$ce] mod=[$ms,$me] '
          'overlap=${overlapEnd - overlapStart}ms',
    );
    final target = result.targetDir;
    expect(File('$target${Platform.pathSeparator}mods${Platform.pathSeparator}m100.jar')
        .existsSync(), isTrue);
    expect(
        File('$target${Platform.pathSeparator}versions${Platform.pathSeparator}1.20.1${Platform.pathSeparator}1.20.1.jar')
            .existsSync(),
        isTrue);
  });
}