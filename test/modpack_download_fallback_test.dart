/// 整合包下载容错回归：对齐 PCL 的「缺文件不静默」策略。
library;

import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/launcher/mod_center.dart';
import 'package:mc_localizer_flutter/launcher/net_engine.dart';

void _writeZip(String path, Map<String, List<int>> entries) {
  final archive = Archive();
  entries.forEach((name, bytes) {
    archive.addFile(ArchiveFile(name, bytes.length, bytes));
  });
  File(path).writeAsBytesSync(ZipEncoder().encode(archive)!);
}

Directory _mcDir(Directory tmp) {
  final mc = Directory('${tmp.path}${Platform.pathSeparator}mc');
  Directory('${mc.path}${Platform.pathSeparator}versions'
          '${Platform.pathSeparator}1.20.1')
      .createSync(recursive: true);
  return mc;
}

void main() {
  group('NetTask 失败文件清单', () {
    test('失败文件的路径进入 failedFiles，成功的不计入', () async {
      final tmp = Directory.systemTemp.createTempSync('net_fail');
      addTearDown(() {
        try {
          tmp.deleteSync(recursive: true);
        } catch (_) {}
      });
      final okPath = '${tmp.path}${Platform.pathSeparator}ok.bin';
      final badPath = '${tmp.path}${Platform.pathSeparator}bad.bin';
      // 用 file:// 之外的无效源确保 bad 必失败，ok 用已有文件直接跳过校验。
      File(okPath).writeAsBytesSync(utf8.encode('ready'));
      final task = NetTask([
        NetFile(const [], okPath),
        NetFile(const ['http://127.0.0.1:1/missing.bin'], badPath),
      ]);
      await task.run();

      expect(task.failed, 1);
      expect(task.failedFiles, [badPath]);
    });
  });

  group('mrpack 空 downloads 文件', () {
    test('无链接但有 sha1 → 加入反查源；两者都无 → 明确计入缺失清单', () async {
      final tmp = Directory.systemTemp.createTempSync('mr_empty');
      addTearDown(() {
        try {
          tmp.deleteSync(recursive: true);
        } catch (_) {}
      });
      final mc = _mcDir(tmp);
      final index = {
        'name': '空链接包',
        'dependencies': {'minecraft': '1.20.1'},
        'files': [
          {
            'path': 'mods/no_link.jar',
            'fileSize': 12,
            'hashes': {'sha1': 'a' * 40},
            'downloads': [],
          },
          {
            'path': 'mods/no_hash.jar',
            'fileSize': 12,
            'hashes': {},
            'downloads': [],
          },
        ],
      };
      final pack = '${tmp.path}${Platform.pathSeparator}empty.mrpack';
      _writeZip(pack, {
        'modrinth.index.json': utf8.encode(jsonEncode(index)),
      });

      List<ModpackMissingFile>? captured;
      await installModpack(
        pack,
        mc.path,
        onMissing: (m) => captured = m,
      );

      expect(captured, isNotNull);
      // no_link.jar 有 sha1，会尝试反查源（反查失败仍进清单）；no_hash.jar 直接解析失败。
      final paths = captured!.map((m) => m.path).toList();
      expect(paths, contains('mods/no_hash.jar'));
      expect(
        captured!.any((m) => m.reason.contains('下载源')),
        isTrue,
        reason: '反查失败的也要明确列出，不能静默丢弃',
      );
    });
  });

  group('CurseForge 宽容错', () {
    test('API 全失败时缺失清单列出每个 mod，不再静默跳过', () async {
      final tmp = Directory.systemTemp.createTempSync('cf_fail');
      addTearDown(() {
        try {
          tmp.deleteSync(recursive: true);
        } catch (_) {}
      });
      final mc = _mcDir(tmp);
      final manifest = {
        'name': '失败包',
        'minecraft': {
          'version': '1.20.1',
          'modLoaders': [
            {'id': 'forge-47.2.0', 'primary': true},
          ],
        },
        'files': [
          {'projectID': 1, 'fileID': 11111111, 'required': true},
          {'projectID': 2, 'fileID': 22222222, 'required': true},
        ],
        'overrides': 'overrides',
      };
      final pack = '${tmp.path}${Platform.pathSeparator}fail.zip';
      _writeZip(pack, {
        'manifest.json': utf8.encode(jsonEncode(manifest)),
      });

      List<ModpackMissingFile>? captured;
      await installModpack(
        pack,
        mc.path,
        onMissing: (m) => captured = m,
      );

      expect(captured, isNotNull);
      expect(captured!.length, 2);
      expect(
        captured!.every((m) => m.reason.contains('重试')),
        isTrue,
        reason: '两轮解析都失败才可计入，且要明确说明已重试',
      );
      // 这个用例故意让两轮 CurseForge API 都失败，单轮网络超时就有 30s，
      // 默认 30s 测试超时会误报；给足两轮重试的时间。
    }, timeout: const Timeout(Duration(minutes: 2)));
  });
}
