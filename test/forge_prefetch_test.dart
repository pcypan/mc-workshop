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

  test('支持库预取失败不阻断安装（交由 installer 自行补齐）', () async {
    final libOk = List<int>.generate(2048, (i) => (i * 5) % 251);
    final requested = <String>[];
    final server = await HttpServer.bind('127.0.0.1', 0);
    addTearDown(() => server.close(force: true));
    server.listen((req) async {
      requested.add(req.uri.path);
      if (req.uri.path == '/missing-1.0.jar') {
        // 该库所有重试都失败：预取应当只记录失败，不抛异常。
        req.response.statusCode = 500;
        await req.response.close();
        return;
      }
      req.response.headers.set('content-length', '${libOk.length}');
      req.response.add(libOk);
      await req.response.close();
    });
    final base = 'http://127.0.0.1:${server.port}';
    String urlOf(String p) => '$base$p?from=maven.minecraftforge.net';

    final tmp = Directory.systemTemp.createTempSync('forge_prefetch_fail');
    addTearDown(() {
      try {
        tmp.deleteSync(recursive: true);
      } catch (_) {}
    });
    final profile = {
      'libraries': [
        {
          'name': 'com.example:ok:1.0',
          'downloads': {
            'artifact': {
              'path': 'com/example/ok/1.0/ok-1.0.jar',
              'url': urlOf('/ok-1.0.jar'),
              'sha1': sha1.convert(libOk).toString(),
              'size': libOk.length,
            },
          },
        },
        {
          'name': 'com.example:missing:1.0',
          'downloads': {
            'artifact': {
              'path': 'com/example/missing/1.0/missing-1.0.jar',
              'url': urlOf('/missing-1.0.jar'),
              'sha1': '0' * 40,
              'size': 1,
            },
          },
        },
      ],
    };
    final jar = File('${tmp.path}${Platform.pathSeparator}installer.jar');
    final archive = Archive()
      ..addFile(ArchiveFile.bytes(
          'install_profile.json', utf8.encode(jsonEncode(profile))));
    jar.writeAsBytesSync(ZipEncoder().encode(archive));

    final mc = Directory('${tmp.path}${Platform.pathSeparator}mc')
      ..createSync(recursive: true);
    final messages = <String>[];
    // 关键回归：以前这里会 throw，把「两个库没抢下来」升级成「整个安装失败」。
    // 现在必须正常返回，并在进度里说明交由 installer 补齐。
    await prefetchForgeProfileLibraries(
      jar.path,
      mc.path,
      source: const DownloadSource(),
      onProgress: (p) => messages.add(p.message),
    );
    expect(
      messages.any((m) => m.contains('交由安装器自行补齐')),
      isTrue,
      reason: '失败项应提示交由安装器补齐，而不是抛异常中断',
    );
    expect(requested.where((p) => p.contains('missing')).length, greaterThan(1),
        reason: '失败项应重试一轮');
  });

  test('classifier 地址无法推导时跳过，不把主 artifact 写进 classifier 路径', () async {
    final libMain = List<int>.generate(1024, (i) => i % 251);
    final requested = <String>[];
    final server = await HttpServer.bind('127.0.0.1', 0);
    addTearDown(() => server.close(force: true));
    server.listen((req) async {
      requested.add(req.uri.path);
      req.response.headers.set('content-length', '${libMain.length}');
      req.response.add(libMain);
      await req.response.close();
    });
    final tmp = Directory.systemTemp.createTempSync('forge_prefetch_cls');
    addTearDown(() {
      try {
        tmp.deleteSync(recursive: true);
      } catch (_) {}
    });
    // artifact.url 里不含 artifact.path，导致 `url.replaceFirst(rel, crel)`
    // 推不出 classifier 地址。此时应跳过该条，而不是拿主 jar 地址去下
    // 一个内容必然不符的文件。
    final profile = {
      'libraries': [
        {
          'name': 'com.example:cls:1.0',
          'downloads': {
            'artifact': {
              'path': 'com/example/cls/1.0/cls-1.0.jar',
              // 地址与 path 不一致（无 /com/example/... 段），无法替换推导。
              'url': 'http://127.0.0.1:${server.port}/opaque-download',
              'sha1': sha1.convert(libMain).toString(),
              'size': libMain.length,
            },
            'classifiers': {
              'sources': {
                'path': 'com/example/cls/1.0/cls-1.0-sources.jar',
                'sha1': '0' * 40,
                'size': 1,
              },
            },
          },
        },
      ],
    };
    final jar = File('${tmp.path}${Platform.pathSeparator}installer.jar');
    final archive = Archive()
      ..addFile(ArchiveFile.bytes(
          'install_profile.json', utf8.encode(jsonEncode(profile))));
    jar.writeAsBytesSync(ZipEncoder().encode(archive));

    final mc = Directory('${tmp.path}${Platform.pathSeparator}mc')
      ..createSync(recursive: true);
    await prefetchForgeProfileLibraries(
      jar.path,
      mc.path,
      source: const DownloadSource(),
    );
    final clsPath = '${mc.path}${Platform.pathSeparator}libraries'
        '${Platform.pathSeparator}com${Platform.pathSeparator}example'
        '${Platform.pathSeparator}cls${Platform.pathSeparator}1.0'
        '${Platform.pathSeparator}cls-1.0-sources.jar';
    expect(File(clsPath).existsSync(), isFalse,
        reason: '推不出 classifier 地址时不应落盘（否则内容必然不符）');
  });
}