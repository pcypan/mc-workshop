import 'dart:io';

import 'package:mc_localizer_flutter/launcher/net_engine.dart';
import 'package:test/test.dart';

/// 同一源断流后续传：不换源、不清 .part，带 Range 接着下。
void main() {
  final data = List<int>.generate(64 * 1024, (i) => i % 251);
  late HttpServer server;
  late String base;
  late Directory tmp;
  var getCount = 0;
  final ranges = <String?>[];

  setUp(() async {
    getCount = 0;
    ranges.clear();
    server = await HttpServer.bind('127.0.0.1', 0);
    base = 'http://127.0.0.1:${server.port}';
    tmp = Directory.systemTemp.createTempSync('netresume_');
    server.listen((req) async {
      if (req.method == 'HEAD') {
        req.response.headers.set('Accept-Ranges', 'bytes');
        req.response.headers.set('Content-Length', '${data.length}');
        await req.response.close();
        return;
      }
      if (req.uri.path == '/flaky') {
        getCount++;
        final range = req.headers.value('range');
        ranges.add(range);
        if (getCount == 1) {
          // 第一次：只发一半就停住不结束，触发停滞超时。
          req.response.statusCode = 200;
          req.response.headers.set('Accept-Ranges', 'bytes');
          req.response.headers.set('Content-Length', '${data.length}');
          req.response.add(data.sublist(0, 20000));
          await req.response.flush();
          return; // 故意不 close
        }
        // 第二次：支持 Range，从断点接着发。
        final start = range == null
            ? 0
            : int.parse(
                RegExp(r'bytes=(\d+)-').firstMatch(range)!.group(1)!);
        req.response.statusCode = 206;
        req.response.headers.set('Accept-Ranges', 'bytes');
        req.response.headers.set(
            'Content-Range', 'bytes $start-${data.length - 1}/${data.length}');
        req.response.headers.set('Content-Length', '${data.length - start}');
        req.response.add(data.sublist(start));
        await req.response.close();
        return;
      }
      req.response.statusCode = 404;
      await req.response.close();
    });
  });

  tearDown(() async {
    await server.close(force: true);
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  });

  test('同一源停滞超时后带 Range 续传，不从头重下', () async {
    final out = '${tmp.path}/flaky.bin';
    final f = NetFile(
      ['$base/flaky'],
      out,
      checker: FileChecker(actualSize: data.length),
    );
    final stages = <String>[];
    await f.download(
      stallTimeout: const Duration(milliseconds: 400),
      onProgress: (p) => stages.add(p.message),
    );
    expect(File(out).readAsBytesSync(), data);
    expect(getCount, 2, reason: '只应重试一次同一源，不切源');
    expect(ranges.first, isNull);
    expect(ranges[1], startsWith('bytes='));
    expect(
      stages.any((m) => m.contains('断点续传重试')),
      isTrue,
      reason: '续传重试应有可见提示',
    );
  }, timeout: const Timeout(Duration(seconds: 20)));

  test('Forge/NeoForge 自己的 maven 走 BMCLAPI 镜像且不重复', () {
    const forge =
        'https://maven.minecraftforge.net/net/minecraftforge/forge/1.20.1-47.4.6/forge-1.20.1-47.4.6-installer.jar';
    expect(DlSources.library(forge), [
      'https://bmclapi2.bangbang93.com/maven/net/minecraftforge/forge/1.20.1-47.4.6/forge-1.20.1-47.4.6-installer.jar',
      forge,
    ]);
    const neo =
        'https://maven.neoforged.net/releases/net/neoforged/neoforge/21.1.172/neoforge-21.1.172-installer.jar';
    expect(DlSources.library(neo), [
      'https://bmclapi2.bangbang93.com/maven/net/neoforged/neoforge/21.1.172/neoforge-21.1.172-installer.jar',
      neo,
    ]);
    // Mojang 官方库仍是三源（两条 BMCLAPI 镜像 + 原址）。
    final mojang = DlSources.library(
      'https://libraries.minecraft.net/com/mojang/gson/gson-2.10.jar',
    );
    expect(mojang.length, 3);
  });
}