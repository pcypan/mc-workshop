import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:mc_localizer_flutter/launcher/net_engine.dart';
import 'package:test/test.dart';

/// 低速切源回归：覆盖「服务器持续以极低速滴数据」这种
/// 间隔够短、不会触发 [streamStallTimeout]、但永远下不完的源。
void main() {
  group('SpeedGuard 纯逻辑', () {
    test('大文件 + 超过宽限期 + 平均速度低于阈值 → 抛 NetSourceTooSlow', () {
      final sw = FakeClock();
      final g = SpeedGuard(
        enabled: true,
        fileBytes: 2 * 1024 * 1024,
        grace: const Duration(seconds: 10),
        minBps: 20 * 1024,
        clock: () => sw,
      );
      sw.advanceMillis(11000);
      expect(() => g.add(1024), throwsA(isA<NetSourceTooSlow>()));
      // 1024 B / 11 s ≈ 93 B/s，远低于 20 KiB/s。
    });

    test('宽限期内不判定', () {
      final sw = FakeClock();
      final g = SpeedGuard(
        enabled: true,
        fileBytes: 2 * 1024 * 1024,
        grace: const Duration(seconds: 10),
        minBps: 20 * 1024,
        clock: () => sw,
      );
      sw.advanceMillis(9000);
      g.add(1);
      expect(() => g.add(1), returnsNormally);
    });

    test('速度达标不误判', () {
      final sw = FakeClock();
      final g = SpeedGuard(
        enabled: true,
        fileBytes: 2 * 1024 * 1024,
        grace: const Duration(seconds: 10),
        minBps: 20 * 1024,
        clock: () => sw,
      );
      sw.advanceMillis(11000);
      g.add(1024 * 1024); // ≈ 95 KB/s
      expect(() => g.add(0), returnsNormally);
    });

    test('小文件不检测', () {
      final sw = FakeClock();
      final g = SpeedGuard(
        enabled: true,
        fileBytes: 512 * 1024,
        grace: const Duration(seconds: 10),
        minBps: 20 * 1024,
        clock: () => sw,
      );
      sw.advanceMillis(60000);
      g.add(1);
      expect(() => g.add(1), returnsNormally);
    });

    test('禁用时不检测', () {
      final sw = FakeClock();
      final g = SpeedGuard(
        enabled: false,
        fileBytes: 2 * 1024 * 1024,
        grace: const Duration(seconds: 10),
        minBps: 20 * 1024,
        clock: () => sw,
      );
      sw.advanceMillis(60000);
      g.add(1);
      expect(() => g.add(1), returnsNormally);
    });
  });

  group('NetFile.download 集成', () {
    late HttpServer server;
    late String base;
    late Directory tmp;
    final big = utf8.encode('x' * (2 * 1024 * 1024));
    final slowTimers = <Timer>[];

    setUpAll(() async {
      server = await HttpServer.bind('127.0.0.1', 0);
      base = 'http://127.0.0.1:${server.port}';
      server.listen((req) {
        final path = req.uri.path;
        // 不声明 Accept-Ranges：强制走单线程下载，低速检测在 chunk 循环里生效。
        req.response.headers.set('Content-Length', '${big.length}');
        if (path == '/slow') {
          if (req.method == 'HEAD') {
            req.response.close();
            return;
          }
          // 每 50ms 滴 1 字节：间隔远短于停滞超时，但速度只有 20 B/s。
          req.response.add(<int>[65]);
          late final Timer t;
          t = Timer.periodic(const Duration(milliseconds: 50), (_) {
            try {
              req.response.add(<int>[65]);
            } catch (_) {
              t.cancel();
            }
          });
          slowTimers.add(t);
          return;
        }
        if (path == '/ok') {
          if (req.method != 'HEAD') req.response.add(big);
          req.response.close();
          return;
        }
        req.response.statusCode = 404;
        req.response.close();
      });
      tmp = Directory.systemTemp.createTempSync('netslow_');
    });

    tearDownAll(() async {
      for (final t in slowTimers) {
        t.cancel();
      }
      await server.close();
      if (tmp.existsSync()) tmp.deleteSync(recursive: true);
    });

    test('低速源自动切到正常源，文件完整落盘', () async {
      final out = '${tmp.path}/slow_then_ok.bin';
      final f = NetFile(
        ['$base/slow', '$base/ok'],
        out,
        checker: FileChecker(actualSize: big.length),
      );
      await f.download(
        // stallTimeout 留长，确保是低速检测先触发切源。
        stallTimeout: const Duration(seconds: 10),
        slowGrace: const Duration(milliseconds: 150),
        slowMinBps: 50 * 1024,
      );
      expect(File(out).readAsBytesSync(), big);
    }, timeout: const Timeout(Duration(seconds: 20)));

    test('开启限速时禁用低速检测（正常源可完成下载）', () async {
      final out = '${tmp.path}/throttled.bin';
      final f2 = NetFile(
        ['$base/ok'],
        out,
        checker: FileChecker(actualSize: big.length),
      );
      await f2.download(
        throttle: (bytes) async {},
        slowGrace: const Duration(milliseconds: 100),
        slowMinBps: 1024 * 1024,
      );
      expect(File(out).readAsBytesSync(), big);
    }, timeout: const Timeout(Duration(seconds: 20)));
  });
}

/// 可控时钟：单测里直接推进时间，不真的 sleep。
class FakeClock implements Stopwatch {
  int _micros = 0;
  bool _running = true;

  void advanceMillis(int ms) {
    if (_running) _micros += ms * 1000;
  }

  @override
  int get elapsedMicroseconds => _micros;

  @override
  Duration get elapsed => Duration(microseconds: _micros);

  @override
  int get elapsedMilliseconds => _micros ~/ 1000;

  @override
  bool get isRunning => _running;

  @override
  void start() => _running = true;

  @override
  void stop() => _running = false;

  @override
  void reset() {
    _micros = 0;
    _running = false;
  }

  @override
  void restart() {
    _micros = 0;
    _running = true;
  }

  @override
  void pause() => _running = false;

  @override
  int get elapsedTicks => _micros;

  @override
  int get frequency => 1000000;
}
