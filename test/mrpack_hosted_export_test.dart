// Modrinth 上传包 hosted 映射：哈希反查结果 → downloads 链接。
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:mc_localizer_flutter/core/http_client.dart';
import 'package:mc_localizer_flutter/core/modrinth_hash_lookup.dart';
import 'package:mc_localizer_flutter/core/modrinth_pack_export.dart';
import 'package:test/test.dart';

class _FakeClient extends http.BaseClient {
  _FakeClient(this._handler);
  final http.Response Function(http.BaseRequest) _handler;
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final r = _handler(request);
    return http.StreamedResponse(
      Stream<List<int>>.fromIterable([r.bodyBytes]),
      r.statusCode,
      headers: r.headers,
    );
  }
}

void main() {
  tearDown(() => resetHttpClientFactory());

  test('/version_files 解析 version id 与下载链接', () async {
    final h = 'a' * 40;
    setHttpClientFactoryForTesting(() => _FakeClient((req) => http.Response(
          jsonEncode({
            h: {
              'project_id': 'PID',
              'id': 'VID',
              'files': [
                {
                  'hashes': {'sha1': h, 'sha512': 'f' * 128},
                  'url': 'https://cdn.modrinth.com/data/PID/versions/VID/jei.jar',
                  'size': 12345,
                },
              ],
            },
          }),
          200,
        )));
    final out = await lookupModrinthVersions([h], fetchTitles: false);
    expect(out[h]!.versionId, 'VID');
    expect(out[h]!.downloadUrl, contains('cdn.modrinth.com'));
    expect(out[h]!.fileSize, 12345);
    expect(out[h]!.sha512, 'f' * 128);
    expect(out[h]!.hasDownload, isTrue);
  });

  test('buildHostedMap 命中下载链接，未命中的不进映射', () {
    final hit = 'a' * 40;
    final miss = 'b' * 40;
    final map = buildHostedMap(
      localSha1: {'jei.jar': hit, 'localmod.jar': miss},
      identities: {
        hit: ModrinthIdentity(
          projectId: 'PID',
          versionId: 'VID',
          downloadUrl: 'https://cdn.modrinth.com/jei.jar',
          sha512: 'f' * 128,
          fileSize: 12345,
        ),
      },
    );
    expect(map.length, 1);
    expect(map['jei.jar']!.downloads, ['https://cdn.modrinth.com/jei.jar']);
    expect(map['jei.jar']!.fileSize, 12345);
    expect(map.containsKey('localmod.jar'), isFalse);
  });

  test('buildHostedMap 忽略大小写路径差异', () {
    final h = 'a' * 40;
    final map = buildHostedMap(
      localSha1: {'Sub/Mod.jar': h},
      identities: {
        h: ModrinthIdentity(
          projectId: 'PID',
          downloadUrl: 'https://cdn.modrinth.com/mod.jar',
        ),
      },
    );
    expect(map.containsKey('sub/mod.jar'), isTrue);
    expect(map['sub/mod.jar']!.fileName, 'Sub/Mod.jar');
  });
}
