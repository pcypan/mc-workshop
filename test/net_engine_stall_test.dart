import 'dart:convert';
import 'dart:io';

import 'package:mc_localizer_flutter/launcher/net_engine.dart';
import 'package:test/test.dart';

/// 验证下载器对「返回 200 后挂住不发数据」的源能停滞超时并切换。
///
/// 这是 1B/s 卡死的回归：旧代码只用 `client.send().timeout(60s)`，
/// 覆盖不到 body 流；服务器返回 200 后不写 body 就会永远等待。
void main() {
  final data = utf8.encode('{"ok":true}');
  late HttpServer server;
  late String base;
  late Directory tmp;

  setUpAll(() async {
    server = await HttpServer.bind('127.0.0.1', 0);
    base = 'http://127.0.0.1:${server.port}';
    server.listen((req) {
      final path = req.uri.path;
      if (path == '/stall') {
        if (req.method == 'HEAD') {
          req.response.headers.set('Accept-Ranges', 'bytes');
          req.response.headers.set('Content-Length', '${data.length}');
          req.response.close();
        } else {
          // 发出响应头和一个字节后挂住：模拟 1B/s 或假死，
          // 响应头已到达客户端，卡的是 body 流读取。
          req.response.add(<int>[0]);
          // 故意不 close —— 让 body 流永远保持打开。
        }
        return;
      }
      if (path == '/ok') {
        req.response.headers.set('Accept-Ranges', 'bytes');
        req.response.headers.set('Content-Length', '${data.length}');
        if (req.method != 'HEAD') req.response.add(data);
        req.response.close();
        return;
      }
      req.response.statusCode = 404;
      req.response.close();
    });
    tmp = Directory.systemTemp.createTempSync('netstall_');
  });

  tearDownAll(() async {
    await server.close();
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  });

  test('挂起源停滞超时后切到正常源，文件完整落盘', () async {
    final out = '${tmp.path}/stall_then_ok.bin';
    final f = NetFile(
      ['$base/stall', '$base/ok'],
      out,
      checker: FileChecker(actualSize: data.length),
    );
    await f.download(stallTimeout: const Duration(milliseconds: 300));
    expect(File(out).readAsBytesSync(), data);
  }, timeout: const Timeout(Duration(seconds: 15)));

  test('全部源都挂起时抛错而不是无限等待', () async {
    final out = '${tmp.path}/all_stall.bin';
    final f = NetFile(
      ['$base/stall', '$base/stall'],
      out,
      checker: FileChecker(actualSize: data.length),
    );
    await expectLater(
      f.download(stallTimeout: const Duration(milliseconds: 300)),
      throwsA(isA<Exception>()),
    );
  }, timeout: const Timeout(Duration(seconds: 15)));
}
