/// 整合包中心（原模块 + PCL 安装链路合并后）的回归测试。
library;

import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/modpack.dart';
import 'package:mc_localizer_flutter/launcher/mod_center.dart';

void _writeZip(String path, Map<String, List<int>> entries) {
  final archive = Archive();
  entries.forEach((name, bytes) {
    archive.addFile(ArchiveFile(name, bytes.length, bytes));
  });
  final encoded = ZipEncoder().encode(archive);
  File(path).writeAsBytesSync(encoded!);
}

Directory _mcDir(Directory tmp) {
  final mc = Directory('${tmp.path}${Platform.pathSeparator}mc');
  Directory('${mc.path}${Platform.pathSeparator}versions'
          '${Platform.pathSeparator}1.20.1')
      .createSync(recursive: true);
  return mc;
}

void main() {
  group('整合包统一安装入口', () {
    test('按压缩包内容识别：.mrpack 改名成 .zip 也能安装', () async {
      final tmp = Directory.systemTemp.createTempSync('pack_merge');
      addTearDown(() {
        try {
          tmp.deleteSync(recursive: true);
        } catch (_) {}
      });
      final mc = _mcDir(tmp);
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(server.close);
      final jar = utf8.encode('fake mod jar content');
      server.listen((req) {
        req.response.headers.set('Content-Length', '${jar.length}');
        req.response.add(jar);
        req.response.close();
      });

      final index = {
        'name': '测试包',
        'dependencies': {'minecraft': '1.20.1'},
        'files': [
          {
            'path': 'mods/test.jar',
            'fileSize': jar.length,
            'hashes': {'sha1': sha1.convert(jar).toString()},
            'downloads': [
              'http://127.0.0.1:${server.port}/test.jar',
            ],
          },
        ],
      };
      // 故意用 .zip 扩展名，验证不再靠后缀判断。
      final pack = '${tmp.path}${Platform.pathSeparator}renamed.zip';
      _writeZip(pack, {
        'modrinth.index.json': utf8.encode(jsonEncode(index)),
        'overrides/config/opts.txt': utf8.encode('override'),
        'client-overrides/options.txt': utf8.encode('client'),
        'server-overrides/server.properties': utf8.encode('server'),
      });

      final (count, name) = await installModpack(pack, mc.path);
      expect(name, '测试包');
      expect(count, 3); // 1 个下载 + 2 个客户端 overrides
      expect(
        File('${mc.path}${Platform.pathSeparator}mods'
                '${Platform.pathSeparator}test.jar')
            .readAsBytesSync(),
        jar,
      );
      expect(
        File('${mc.path}${Platform.pathSeparator}config'
                '${Platform.pathSeparator}opts.txt')
            .readAsStringSync(),
        'override',
      );
      expect(
        File('${mc.path}${Platform.pathSeparator}options.txt')
            .readAsStringSync(),
        'client',
      );
      expect(
        File('${mc.path}${Platform.pathSeparator}server.properties')
            .existsSync(),
        isFalse,
      );
    });

    test('CurseForge manifest 的多级 overrides 前缀正确剥离', () async {
      final tmp = Directory.systemTemp.createTempSync('pack_cf');
      addTearDown(() {
        try {
          tmp.deleteSync(recursive: true);
        } catch (_) {}
      });
      final mc = _mcDir(tmp);
      final manifest = {
        'name': 'CF 包',
        'version': '1.0',
        'minecraft': {
          'version': '1.20.1',
          'modLoaders': [
            {'id': 'forge-47.0.0', 'primary': true},
          ],
        },
        'overrides': 'overrides/custom/',
        'files': <dynamic>[],
      };
      final pack = '${tmp.path}${Platform.pathSeparator}cf.zip';
      _writeZip(pack, {
        'manifest.json': utf8.encode(jsonEncode(manifest)),
        'overrides/custom/config/a.cfg': utf8.encode('cfg-content'),
      });

      final (count, name) = await installModpack(pack, mc.path);
      expect(name, 'CF 包');
      expect(count, 1);
      expect(
        File('${mc.path}${Platform.pathSeparator}config'
                '${Platform.pathSeparator}a.cfg')
            .readAsStringSync(),
        'cfg-content',
      );
    });

    test('索引里的路径穿越被拒绝，不会写到游戏目录之外', () async {
      final tmp = Directory.systemTemp.createTempSync('pack_evil');
      addTearDown(() {
        try {
          tmp.deleteSync(recursive: true);
        } catch (_) {}
      });
      final mc = _mcDir(tmp);
      final index = {
        'name': '坏包',
        'dependencies': {'minecraft': '1.20.1'},
        'files': [
          {
            'path': '../evil.jar',
            'downloads': ['http://127.0.0.1:1/evil.jar'],
          },
        ],
      };
      final pack = '${tmp.path}${Platform.pathSeparator}evil.mrpack';
      _writeZip(pack, {
        'modrinth.index.json': utf8.encode(jsonEncode(index)),
        'overrides/../evil.txt': utf8.encode('evil'),
      });

      await expectLater(
        installModpack(pack, mc.path),
        throwsA(isA<Exception>().having(
          (e) => e.toString(),
          'message',
          contains('非法文件路径'),
        )),
      );
      expect(
        File('${tmp.path}${Platform.pathSeparator}evil.jar').existsSync(),
        isFalse,
      );
    });

    test('目录输入与不存在的包给出明确错误', () async {
      final tmp = Directory.systemTemp.createTempSync('pack_err');
      addTearDown(() {
        try {
          tmp.deleteSync(recursive: true);
        } catch (_) {}
      });
      final mc = _mcDir(tmp);
      await expectLater(
        installModpack(tmp.path, mc.path),
        throwsA(isA<Exception>().having(
          (e) => e.toString(),
          'message',
          contains('重打包'),
        )),
      );
      await expectLater(
        installModpack('${tmp.path}${Platform.pathSeparator}none.mrpack', mc.path),
        throwsA(isA<Exception>().having(
          (e) => e.toString(),
          'message',
          contains('不存在'),
        )),
      );
    });
  });

  group('整合包本地处理', () {
    test('缺失文件保留全部下载源 / 大小 / 哈希，旧接口仍兼容', () {
      final tmp = Directory.systemTemp.createTempSync('pack_missing');
      addTearDown(() {
        try {
          tmp.deleteSync(recursive: true);
        } catch (_) {}
      });
      final index = {
        'files': [
          {
            'path': 'mods/a.jar',
            'fileSize': 123,
            'hashes': {'sha1': 'abc'},
            'downloads': ['url1', 'url2'],
          },
        ],
      };
      final all = modpackMissingFiles(tmp.path, index);
      expect(all.length, 1);
      expect(all.first.urls, ['url1', 'url2']);
      expect(all.first.size, 123);
      expect(all.first.sha1, 'abc');
      expect(modpackMissingMods(tmp.path, index), [
        ('mods/a.jar', 'url1'),
      ]);

      File('${tmp.path}${Platform.pathSeparator}mods'
              '${Platform.pathSeparator}a.jar')
          .createSync(recursive: true);
      expect(modpackMissingFiles(tmp.path, index), isEmpty);
    });

    test('安全落点校验覆盖 Windows 保留名与 NTFS 数据流', () {
      final tmp = Directory.systemTemp.createTempSync('pack_safe');
      addTearDown(() {
        try {
          tmp.deleteSync(recursive: true);
        } catch (_) {}
      });
      expect(safeModpackTarget(tmp.path, 'mods/a.jar'), isNotNull);
      expect(safeModpackTarget(tmp.path, '../evil.jar'), isNull);
      expect(safeModpackTarget(tmp.path, 'CON.jar'), isNull);
      expect(safeModpackTarget(tmp.path, 'a:b.jar'), isNull);
      expect(safeModpackTarget(tmp.path, 'a.jar '), isNull);
    });
  });
}
