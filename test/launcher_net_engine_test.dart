import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:mc_localizer_flutter/launcher/downloader.dart';
import 'package:mc_localizer_flutter/launcher/net_engine.dart';
import 'package:test/test.dart';

void main() {
  final big = List<int>.generate(700 * 1024, (i) => i % 251);
  final small = utf8.encode('{"ok":true}');
  final srcA = utf8.encode('AAAA' * 4096);
  final srcB = utf8.encode('BBBB' * 4096);
  final seen = <String>[];
  late HttpServer server;
  late String base;
  late Directory tmp;

  setUpAll(() async {
    server = await HttpServer.bind('127.0.0.1', 0);
    base = 'http://127.0.0.1:${server.port}';
    server.listen((req) {
      final key = '${req.method} ${req.uri.path} ${req.headers.value('range')}';
      seen.add(key);
      if (req.uri.path == '/bad') {
        req.response.statusCode = 500;
        req.response.close();
        return;
      }
      // HEAD 正常（保住已有 .part）、GET 直接 500：用来隔离「换源续传」这一条路径。
      if (req.uri.path == '/badhead') {
        if (req.method == 'HEAD') {
          req.response.headers.set('Accept-Ranges', 'bytes');
          req.response.headers.set('Content-Length', '${srcB.length}');
          req.response.close();
          return;
        }
        req.response.statusCode = 500;
        req.response.close();
        return;
      }
      if (req.uri.path == '/norange') {
        // 不声明 Accept-Ranges，且 GET 永远忽略 Range 返回完整内容。
        req.response.headers.set('Content-Length', '${small.length}');
        if (req.method != 'HEAD') req.response.add(small);
        req.response.close();
        return;
      }
      final data = req.uri.path == '/small'
          ? small
          : req.uri.path == '/srca'
              ? srcA
              : req.uri.path == '/srcb'
                  ? srcB
                  : big;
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
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  });

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('neteng_');
    seen.clear();
  });

  group('DlSources（PCL 源规则）', () {
    test('资源文件：镜像 + 官方两个源', () {
      final urls = DlSources.resource(
        'https://resources.download.minecraft.net/ab/abcdef',
      );
      expect(urls.length, 2);
      // 几千个资源小文件的瓶颈是单请求延迟，官方在前、镜像兜底。
      expect(urls.first, contains('resources.download.minecraft.net'));
      expect(
        urls.last,
        'https://bmclapi2.bangbang93.com/assets/ab/abcdef',
      );
    });

    test('元数据 JSON 走镜像后必须保留原址兜底', () {
      // BMCLAPI 整站不可达时，版本 json / 加载器 profile 若只请求镜像，
      // 安装会直接断在「版本描述」阶段。
      final urls = jsonSourceUrls(
        const DownloadSource(),
        'https://piston-meta.mojang.com/mc/game/1.20.1.json',
      );
      expect(urls.length, 2);
      expect(urls.first, startsWith('https://bmclapi2.bangbang93.com'));
      expect(urls.last, 'https://piston-meta.mojang.com/mc/game/1.20.1.json');
      final direct = jsonSourceUrls(
        const DownloadSource(useMirror: false),
        'https://piston-meta.mojang.com/mc/game/1.20.1.json',
      );
      expect(direct, ['https://piston-meta.mojang.com/mc/game/1.20.1.json']);
    });

    test('加载器库也保留原址兜底，镜像整体不可达时不至于全挂', () {
      // 原址是加载器自己的 maven（或 Mojang 官方域），本身有效；
      // BMCLAPI 偶发整站不可达时，没有这一层会让加载器库全部失败。
      final urls = DlSources.library(
        'https://libraries.minecraft.net/net/neoforged/neoforge/x.jar',
      );
      expect(urls.length, 3);
      expect(urls.first, contains('/maven/'));
      expect(urls[1], contains('/libraries/'));
      expect(urls[2], 'https://libraries.minecraft.net/net/neoforged/neoforge/x.jar');
    });

    test('原版库三个源：maven / libraries / 官方', () {
      final urls = DlSources.library(
        'https://libraries.minecraft.net/com/mojang/gson/gson-2.10.jar',
      );
      expect(urls.length, 3);
      expect(urls.last, contains('libraries.minecraft.net'));
    });
  });

  group('FileChecker', () {
    test('校验 JSON / 大小 / SHA1 / MD5', () {
      final f = File('${tmp.path}/a.json')..writeAsBytesSync(small);
      final sha = sha1.convert(small).toString();
      expect(
        FileChecker(isJson: true, actualSize: small.length, hash: sha)
            .verify(f.path),
        isNull,
      );
      expect(
        FileChecker(actualSize: small.length + 1).verify(f.path),
        contains('大小不符'),
      );
      expect(FileChecker(hash: '0' * 40).verify(f.path), '哈希不符');
      expect(
        FileChecker(
          hash: md5.convert(small).toString(),
        ).verify(f.path),
        isNull,
      );
      expect(FileChecker(isJson: true).verify(f.path), isNull);
      f.writeAsStringSync('{bad json');
      expect(FileChecker(isJson: true).verify(f.path), 'JSON 损坏');
    });
  });

  group('NetFile 下载', () {
    test('小文件单线程 + SHA1 校验', () async {
      final out = '${tmp.path}/small.json';
      final nf = NetFile(
        ['$base/small'],
        out,
        checker: FileChecker(
          actualSize: small.length,
          hash: sha1.convert(small).toString(),
          isJson: true,
        ),
      );
      expect(await nf.download(), isTrue);
      expect(File(out).readAsBytesSync(), small);
      // 已存在且校验通过 → 不再下载
      expect(await nf.download(), isFalse);
    });

    test('大文件分块下载并合并（4 块）', () async {
      final out = '${tmp.path}/big.jar';
      final nf = NetFile(
        ['$base/big'],
        out,
        checker: FileChecker(actualSize: big.length),
      );
      expect(await nf.download(), isTrue);
      expect(File(out).lengthSync(), big.length);
      expect(seen.where((s) => s.contains('bytes=')).length,
          greaterThanOrEqualTo(4));
      expect(File('$out.part0').existsSync(), isFalse);
    });

    test('断点续传：预写部分 .part 仍能补齐并校验', () async {
      final out = '${tmp.path}/resume.bin';
      final cut = 100 * 1024;
      File('$out.part').writeAsBytesSync(big.sublist(0, cut));
      final nf = NetFile(
        ['$base/big'],
        out,
        checker: FileChecker(
          actualSize: big.length,
          hash: sha1.convert(big).toString(),
        ),
      );
      expect(await nf.download(), isTrue);
      expect(File(out).readAsBytesSync(), big);
      expect(seen.any((s) => s.contains('bytes=$cut-')), isTrue);
    });

    test('第一个源失败后自动切到第二个源', () async {
      final out = '${tmp.path}/fallback.bin';
      final nf = NetFile(
        ['$base/bad', '$base/small'],
        out,
        checker: FileChecker(actualSize: small.length),
      );
      expect(await nf.download(), isTrue);
      expect(File(out).readAsBytesSync(), small);
      expect(seen.any((s) => s.contains('/bad')), isTrue);
      expect(seen.any((s) => s.contains('/small')), isTrue);
    });

    test('远端未给大小（actualSize=0）时不会误判校验失败', () async {
      final out = '${tmp.path}/nosize.bin';
      final nf = NetFile(
        ['$base/small'],
        out,
        checker: FileChecker(actualSize: 0),
      );
      expect(await nf.download(), isTrue);
      expect(File(out).readAsBytesSync(), small);
      expect(await nf.download(), isFalse);
    });

    test('目标文件已存在但哈希不符时能覆盖而不是改名失败', () async {
      final out = '${tmp.path}/existing.bin';
      File(out).writeAsBytesSync(List<int>.filled(small.length, 0));
      final nf = NetFile(
        ['$base/small'],
        out,
        checker: FileChecker(
          actualSize: small.length,
          hash: sha1.convert(small).toString(),
        ),
      );
      expect(await nf.download(), isTrue);
      expect(File(out).readAsBytesSync(), small);
    });

    test('服务器不支持 Range 时有 .part 也能完整重下', () async {
      final out = '${tmp.path}/norange.bin';
      File('$out.part').writeAsBytesSync(utf8.encode('junk'));
      final nf = NetFile(
        ['$base/norange'],
        out,
        checker: FileChecker(
          actualSize: small.length,
          hash: sha1.convert(small).toString(),
        ),
      );
      expect(await nf.download(), isTrue);
      expect(File(out).readAsBytesSync(), small);
    });

    test('换源时不复用前源的 .part 续传数据', () async {
      final out = '${tmp.path}/switch.bin';
      File('$out.part')
          .writeAsBytesSync(srcA.sublist(0, srcA.length ~/ 2));
      final nf = NetFile(
        ['$base/bad', '$base/srcb'],
        out,
        checker: FileChecker(
          actualSize: srcB.length,
          hash: sha1.convert(srcB).toString(),
        ),
      );
      expect(await nf.download(), isTrue);
      expect(File(out).readAsBytesSync(), srcB);
    });

    test('错误哈希导致所有源失败', () async {
      final out = '${tmp.path}/hashbad.bin';
      final nf = NetFile(
        ['$base/small'],
        out,
        checker: FileChecker(hash: 'f' * 40),
      );
      await expectLater(nf.download(), throwsA(isA<Exception>()));
    });

    test('allowPieces=false 时大文件也走单连接，不发分块 Range', () async {
      seen.clear();
      final out = '${tmp.path}/single.bin';
      final nf = NetFile(
        ['$base/big'],
        out,
        checker: FileChecker(actualSize: big.length),
        allowPieces: false,
      );
      expect(await nf.download(), isTrue);
      expect(File(out).lengthSync(), big.length);
      expect(seen.where((s) => s.startsWith('GET ')).length, 1,
          reason: '单连接只需要一次 GET，不该出现 4 路分块');
      expect(seen.where((s) => s.contains('bytes=')).length, 0);
    });

    test('allowCrossSourceResume=true 时换源仍带已有 .part 续传', () async {
      seen.clear();
      final out = '${tmp.path}/crossresume.bin';
      final cut = srcB.length ~/ 2;
      File('$out.part').writeAsBytesSync(srcB.sublist(0, cut));
      final nf = NetFile(
        ['$base/badhead', '$base/srcb'],
        out,
        checker: FileChecker(
          actualSize: srcB.length,
          hash: sha1.convert(srcB).toString(),
        ),
        allowCrossSourceResume: true,
      );
      expect(await nf.download(), isTrue);
      expect(File(out).readAsBytesSync(), srcB);
      expect(
        seen.any((s) => s.contains('/srcb') && s.contains('bytes=$cut-')),
        isTrue,
        reason: '切到第二个源时应从已下载字节继续，而不是从 0 重下',
      );
    });
  });

  group('NetTask 批量', () {
    test('并发下载并聚合进度，允许部分失败', () async {
      final files = [
        NetFile(['$base/small'], '${tmp.path}/t1.bin',
            checker: FileChecker(actualSize: small.length)),
        NetFile(['$base/bad'], '${tmp.path}/t2.bin'),
        NetFile(['$base/big'], '${tmp.path}/t3.bin',
            checker: FileChecker(actualSize: big.length)),
      ];
      final task = NetTask(files);
      final reports = <NetProgress>[];
      await task.run(concurrency: 3, onProgress: reports.add);
      expect(task.failed, 1);
      expect(File('${tmp.path}/t1.bin').existsSync(), isTrue);
      expect(File('${tmp.path}/t3.bin').lengthSync(), big.length);
      expect(reports.isNotEmpty, isTrue);
      expect(reports.last.done, reports.last.total);
    });

    test('分块文件逐块明细回调：块数>1 且各块字节和等于文件大小', () async {
      final files = [
        NetFile(['$base/big'], '${tmp.path}/pieces.bin',
            checker: FileChecker(actualSize: big.length)),
      ];
      final pieceReports = <List<int>>[];
      await NetTask(files).run(
        onFilePieces: (i, done) => pieceReports.add(List<int>.from(done)),
      );
      expect(pieceReports, isNotEmpty, reason: '分块下载应上报明细');
      final last = pieceReports.last;
      expect(last.length, greaterThan(1), reason: '大文件应切成多块');
      expect(last.fold<int>(0, (a, b) => a + b), big.length);
      expect(File('${tmp.path}/pieces.bin').lengthSync(), big.length);
    });

    test('小文件（不分块）不触发分块明细回调', () async {
      final files = [
        NetFile(['$base/small'], '${tmp.path}/nopieces.bin',
            checker: FileChecker(actualSize: small.length)),
      ];
      final pieceReports = <List<int>>[];
      await NetTask(files).run(
        onFilePieces: (i, done) => pieceReports.add(List<int>.from(done)),
      );
      expect(pieceReports, isEmpty);
    });
  });
}
