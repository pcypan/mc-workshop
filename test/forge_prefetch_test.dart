import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/launcher/downloader.dart';

void main() {
  test('预下载 install_profile 声明的 Forge 支持库到 libraries/', () async {
    final libA = List<int>.generate(4096, (i) => i % 251);
    final libB = List<int>.generate(1024, (i) => (i * 3) % 253);
    final libC = List<int>.generate(2048, (i) => (i * 7) % 241);
    final requested = <String>[];
    final server = await HttpServer.bind('127.0.0.1', 0);
    addTearDown(() => server.close(force: true));
    server.listen((req) async {
      requested.add(req.uri.path);
      final bytes = switch (req.uri.path) {
        '/a-1.0.jar' => libA,
        '/b-2.0.jar' => libB,
        '/c-3.0.jar' => libC,
        _ => null,
      };
      if (bytes == null) {
        req.response.statusCode = 404;
        await req.response.close();
        return;
      }
      req.response.headers.set('content-length', '${bytes.length}');
      req.response.add(bytes);
      await req.response.close();
    });
    final base = 'http://127.0.0.1:${server.port}';
    String urlOf(String path) => '$base$path?from=maven.minecraftforge.net';

    final tmp = Directory.systemTemp.createTempSync('forge_prefetch');
    addTearDown(() {
      try {
        tmp.deleteSync(recursive: true);
      } catch (_) {}
    });
    final profile = {
      'libraries': [
        {
          'name': 'com.example:a:1.0',
          'downloads': {
            'artifact': {
              'path': 'com/example/a/1.0/a-1.0.jar',
              'url': urlOf('/a-1.0.jar'),
              'sha1': sha1.convert(libA).toString(),
              'size': libA.length,
            },
          },
        },
        {
          'name': 'com.example:b:2.0',
          'downloads': {
            'artifact': {
              'path': 'com/example/b/2.0/b-2.0.jar',
              'url': urlOf('/b-2.0.jar'),
              'sha1': sha1.convert(libB).toString(),
              'size': libB.length,
            },
          },
        },
        {
          // 仅服务端库不应被客户端安装预下载
          'name': 'com.example:server:1.0',
          'serverOnly': true,
          'downloads': {
            'artifact': {
              'path': 'com/example/server/1.0/server-1.0.jar',
              'url': urlOf('/should-not-download.jar'),
              'sha1': '0' * 40,
              'size': 1,
            },
          },
        },
      ],
    };
    final jar = File('${tmp.path}${Platform.pathSeparator}installer.jar');
    final versionJson = {
      'libraries': [
        {
          'name': 'org.example:c:3.0',
          'downloads': {
            'artifact': {
              'path': 'org/example/c/3.0/c-3.0.jar',
              'url': urlOf('/c-3.0.jar'),
              'sha1': sha1.convert(libC).toString(),
              'size': libC.length,
            },
          },
        },
      ],
    };
    final archive = Archive()
      ..addFile(ArchiveFile.bytes(
          'install_profile.json', utf8.encode(jsonEncode(profile))))
      ..addFile(ArchiveFile.bytes(
          'version.json', utf8.encode(jsonEncode(versionJson))));
    jar.writeAsBytesSync(ZipEncoder().encode(archive));

    final mc = Directory('${tmp.path}${Platform.pathSeparator}mc')
      ..createSync(recursive: true);
    final stages = <String>[];
    await prefetchForgeProfileLibraries(
      jar.path,
      mc.path,
      source: const DownloadSource(),
      onProgress: (p) => stages.add(p.stage),
    );

    final libRoot = '${mc.path}${Platform.pathSeparator}libraries${Platform.pathSeparator}';
    expect(
      File('${libRoot}com${Platform.pathSeparator}example${Platform.pathSeparator}a${Platform.pathSeparator}1.0${Platform.pathSeparator}a-1.0.jar')
          .readAsBytesSync(),
      libA,
    );
    expect(
      File('${libRoot}com${Platform.pathSeparator}example${Platform.pathSeparator}b${Platform.pathSeparator}2.0${Platform.pathSeparator}b-2.0.jar')
          .readAsBytesSync(),
      libB,
    );
    expect(
      File('${libRoot}org${Platform.pathSeparator}example${Platform.pathSeparator}c${Platform.pathSeparator}3.0${Platform.pathSeparator}c-3.0.jar')
          .readAsBytesSync(),
      libC,
    );
    expect(
      File('${libRoot}com${Platform.pathSeparator}example${Platform.pathSeparator}server${Platform.pathSeparator}1.0${Platform.pathSeparator}server-1.0.jar')
          .existsSync(),
      isFalse,
    );
    expect(requested, isNot(contains('/should-not-download.jar')));
    expect(stages, contains('Forge 支持库'));
  });

  test('没有 install_profile / 坏 jar 时静默跳过，不阻断安装', () async {
    final tmp = Directory.systemTemp.createTempSync('forge_prefetch_bad');
    addTearDown(() {
      try {
        tmp.deleteSync(recursive: true);
      } catch (_) {}
    });
    final bad = File('${tmp.path}${Platform.pathSeparator}bad.jar')
      ..writeAsStringSync('not a zip');
    await prefetchForgeProfileLibraries(
      bad.path,
      tmp.path,
      source: const DownloadSource(),
    );
  });
}