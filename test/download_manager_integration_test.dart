// 下载管理接入：阶段型会话与 NetTask 逐文件回调。
import 'dart:convert';
import 'dart:io';

import 'package:mc_localizer_flutter/launcher/download_manager.dart';
import 'package:mc_localizer_flutter/launcher/download_registry.dart';
import 'package:mc_localizer_flutter/launcher/downloader.dart'
    show DownloadTaskProgress, DownloadSource, LaunchFileKind, MissingLaunchFile;
import 'package:mc_localizer_flutter/launcher/net_engine.dart'
    show FileChecker, NetFile, NetTask;
import 'package:test/test.dart';

late Directory _tmp;

void main() {
  setUp(() => _tmp = Directory.systemTemp.createTempSync('dmi_test_'));
  tearDown(() {
    if (_tmp.existsSync()) _tmp.deleteSync(recursive: true);
  });

  late HttpServer server;
  late String base;
  final small = utf8.encode('{"ok":true}');
  final big = List<int>.generate(700 * 1024, (i) => i % 251);

  setUpAll(() async {
    server = await HttpServer.bind('127.0.0.1', 0);
    base = 'http://127.0.0.1:${server.port}';
    server.listen((req) {
      final data = req.uri.path == '/big' ? big : small;
      if (req.method == 'HEAD') {
        req.response.headers.set('Accept-Ranges', 'bytes');
        req.response.headers.set('Content-Length', '${data.length}');
        req.response.close();
        return;
      }
      final range = req.headers.value('range');
      if (range != null) {
        final m = RegExp(r'bytes=(\d+)-(\d*)').firstMatch(range);
        if (m == null) {
          req.response.statusCode = 400;
          req.response.close();
          return;
        }
        final s = int.parse(m.group(1)!);
        final e = m.group(2)!.isEmpty
            ? data.length - 1
            : int.parse(m.group(2)!);
        req.response.statusCode = 206;
        req.response.headers.set('Content-Length', '${e - s + 1}');
        req.response.add(data.sublist(s, e + 1));
        req.response.close();
        return;
      }
      req.response.headers.set('Accept-Ranges', 'bytes');
      req.response.headers.set('Content-Length', '${data.length}');
      req.response.add(data);
      req.response.close();
    });
  });

  tearDownAll(() async {
    await server.close();
  });

  NetFile existingFile([String name = 'a.txt']) {
    final p = '${_tmp.path}${Platform.pathSeparator}$name';
    File(p).writeAsStringSync('already downloaded');
    // 源故意用不可达地址：校验通过时应直接跳过，不触发网络。
    return NetFile(
      ['https://invalid.example/$name'],
      p,
      checker: const FileChecker(minSize: 1),
    );
  }

  test('阶段型会话：上报进度、完成与失败', () {
    final reg = DownloadRegistry.testing();
    final manager = DownloadManager(registry: reg);

    final ok = manager.startStaged(
      '安装原版',
      stages: const ['版本描述', '库'],
    );
    expect(reg.sessions.single.items.length, 2);
    ok.report(const DownloadTaskProgress('版本描述', 1, 1, '已保存'));
    expect(reg.sessions.single.items.first.status, DownloadItemStatus.done);
    ok.report(const DownloadTaskProgress('库', 3, 10, '下载中'));
    expect(
      reg.sessions.single.items.last.status,
      DownloadItemStatus.running,
    );
    ok.finish();
    expect(reg.sessions.single.status, DownloadSessionStatus.done);

    final bad = manager.startStaged('失败流程', stages: const ['查询']);
    bad.fail('boom');
    expect(reg.sessions.first.status, DownloadSessionStatus.failed);
    expect(reg.sessions.first.items.first.error, contains('boom'));
  });

  test('阶段型会话：未知阶段动态补项', () {
    final reg = DownloadRegistry.testing();
    final tracker = DownloadManager(registry: reg)
        .startStaged('安装加载器', stages: const ['加载器']);
    tracker.report(const DownloadTaskProgress('安装包', 1, 1, 'ready'));
    expect(reg.sessions.single.items.length, 2);
    expect(reg.sessions.single.items.last.label, '安装包');
  });

  test('NetTask 新增逐文件回调：已存在文件标记 skipped', () async {
    final nf = existingFile();
    final done = <int, bool>{};
    await NetTask([nf]).run(
      onFileDone: (i, skipped) => done[i] = skipped,
    );
    expect(done, {0: true});
  });

  test('runNetTask：登记会话并把已存在文件标记完成', () async {
    final reg = DownloadRegistry.testing();
    final manager = DownloadManager(registry: reg);
    final session = await manager.runNetTask('测试下载', [existingFile()]);

    expect(session.label, '测试下载');
    expect(session.items.single.status, DownloadItemStatus.done);
    expect(reg.sessions.single.id, session.id);
  });

  test('runNetTask：原页面取消开关也能中断会话', () async {
    final reg = DownloadRegistry.testing();
    final manager = DownloadManager(registry: reg);
    var cancelRequested = true;
    final session = await manager.runNetTask(
      '取消测试',
      [existingFile('b.txt')],
      cancel: () => cancelRequested,
    );
    expect(session.cancelled, isTrue);
    expect(session.status, DownloadSessionStatus.cancelled);
  });

  test('runNetTask：注入单条/全部重试回调（失败项可重试转完成）', () async {
    final reg = DownloadRegistry.testing();
    final manager = DownloadManager(registry: reg);
    final p = '${_tmp.path}${Platform.pathSeparator}retry.txt';
    if (File(p).existsSync()) File(p).deleteSync();
    // 不可达本地端口：连接立即被拒，构造一个失败项。
    final nf = NetFile(
      ['http://127.0.0.1:1/retry.txt'],
      p,
      checker: const FileChecker(minSize: 1),
    );
    final session = await manager.runNetTask('重试测试', [nf]);

    // 关键回归：两类重试回调必须注入，否则 UI 按钮永远不出现。
    expect(session.retryItem, isNotNull);
    expect(session.retryAll, isNotNull);
    expect(session.items.single.status, DownloadItemStatus.failed);

    // 模拟重试成功：本地写入合法文件，校验通过后引擎直接标记完成。
    File(p).writeAsStringSync('recovered');
    await reg.retryItem(session, session.items.single);
    expect(session.items.single.status, DownloadItemStatus.done);
    expect(session.status, DownloadSessionStatus.done);
  });

  test('runNetTask：取消过的会话重试后门已重置，可继续下载', () async {
    final reg = DownloadRegistry.testing();
    final manager = DownloadManager(registry: reg);
    final p = '${_tmp.path}${Platform.pathSeparator}cancelled.txt';
    if (File(p).existsSync()) File(p).deleteSync();
    final nf = NetFile(
      ['http://127.0.0.1:1/cancelled.txt'],
      p,
      checker: const FileChecker(minSize: 1),
    );
    // 先整场取消：门进入 cancelled 状态。
    var cancelRequested = true;
    final session = await manager.runNetTask(
      '取消再重试',
      [nf],
      cancel: () => cancelRequested,
    );
    expect(session.status, DownloadSessionStatus.cancelled);

    // 用户重试前清掉原页面的取消开关；写入合法文件让重试不需要网络。
    cancelRequested = false;
    File(p).writeAsStringSync('ok');
    await reg.retryAll(session);
    expect(session.cancelled, isFalse);
    expect(session.items.single.status, DownloadItemStatus.done);
  });

  test('repair：会话也注入重试回调', () async {
    final reg = DownloadRegistry.testing();
    final manager = DownloadManager(registry: reg);
    final p = '${_tmp.path}${Platform.pathSeparator}lib.jar';
    File(p).writeAsStringSync('present');
    final f = MissingLaunchFile(
      kind: LaunchFileKind.library,
      path: p,
      url: 'https://invalid.example/lib.jar',
      size: 7,
      label: 'lib',
    );
    final session = await manager.repair(
      mcDir: _tmp.path,
      versionId: 'test',
      files: [f],
      source: const DownloadSource(),
    );
    expect(session.retryItem, isNotNull);
    expect(session.retryAll, isNotNull);
    expect(session.items.single.status, DownloadItemStatus.done);
  });

  test('runNetTask：分块下载把明细写入 DownloadItem.pieces（可视化数据源）', () async {
    final reg = DownloadRegistry.testing();
    final manager = DownloadManager(registry: reg);
    final out = '${_tmp.path}${Platform.pathSeparator}pieces.jar';
    final nf = NetFile(
      ['$base/big'],
      out,
      checker: FileChecker(actualSize: big.length),
    );
    final session = await manager.runNetTask('分块测试', [nf]);

    expect(session.items.single.status, DownloadItemStatus.done);
    expect(File(out).lengthSync(), big.length);
    // 大文件走了分块并发：pieces 应记录各块完成字节数，且总和等于文件大小。
    final pieces = session.items.single.pieces;
    expect(pieces.length, greaterThan(1), reason: '大文件应切成多块');
    expect(pieces.fold<int>(0, (a, b) => a + b), big.length);
  });

  test('暂停门在发请求之前生效：暂停期间不应发出任何 GET', () async {
    final reg = DownloadRegistry.testing();
    final manager = DownloadManager(registry: reg);
    final requests = <String>[];
    final server = await HttpServer.bind('127.0.0.1', 0);
    addTearDown(() => server.close(force: true));
    server.listen((req) {
      requests.add(req.uri.path);
      final data = utf8.encode('paused-gate');
      req.response.headers.set('content-length', '${data.length}');
      req.response.add(data);
      req.response.close();
    });
    final out = '${_tmp.path}${Platform.pathSeparator}gate.txt';
    final nf = NetFile(
      ['http://127.0.0.1:${server.port}/gate'],
      out,
      checker: const FileChecker(minSize: 1),
    );
    // 先挂起暂停门，再启动下载：请求必须被拦在门后。
    final gate = <String, DownloadGate>{nf.localPath: DownloadGate()};
    gate[nf.localPath]!.pause();
    final run = manager.runNetTask(
      '暂停门测试',
      [nf],
      gate: gate[nf.localPath]!.gate,
    );
    await Future<void>.delayed(const Duration(milliseconds: 150));
    expect(requests, isEmpty, reason: '暂停期间不应发出 GET/HEAD');
    gate[nf.localPath]!.resume();
    await run;
    expect(requests, isNotEmpty);
    expect(File(out).readAsStringSync(), 'paused-gate');
  });
}
