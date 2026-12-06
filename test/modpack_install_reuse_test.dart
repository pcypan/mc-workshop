/// 整合包安装的「本地复用」回归测试。
///
/// 汉化页与安装现在共用 [LocalModIndex]：目标已有、或汉化工作目录里已有
/// 同一个 Mod 时不再下载。这里直接跑 installModpack，断言不产生网络下载
/// （清单故意只给不可达地址，若复用失效会走下载并失败）。
library;

import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/modpack_resources.dart'
    show CfLinkCache;
import 'package:mc_localizer_flutter/launcher/mod_center.dart';

import 'support/temp_cleanup.dart';

const _sha1 = '0123456789abcdef0123456789abcdef01234567';

void main() {
  late Directory tmp;

  setUp(() => tmp = Directory.systemTemp.createTempSync('pack_reuse_'));
  tearDown(() => deleteTempDirQuietly(tmp));

  String write(String name, List<int> bytes) {
    final f = File('${tmp.path}${Platform.pathSeparator}$name');
    f.parent.createSync(recursive: true);
    f.writeAsBytesSync(bytes);
    return f.path;
  }

  /// 构造最小 .mrpack：清单 + 可选 overrides 条目。
  String mrpack(
    List<Map<String, dynamic>> files, {
    Map<String, List<int>> overrides = const {},
  }) {
    final index = jsonEncode({
      'formatVersion': 1,
      'game': 'minecraft',
      'versionId': '1.0.0',
      'name': 'ReusePack',
      'dependencies': {'minecraft': '1.20.1', 'forge': '47.4.6'},
      'files': files,
    });
    final zip = Archive()
      ..addFile(ArchiveFile(
        'modrinth.index.json',
        utf8.encode(index).length,
        utf8.encode(index),
      ));
    for (final e in overrides.entries) {
      zip.addFile(ArchiveFile('overrides/${e.key}', e.value.length, e.value));
    }
    return write('pack.mrpack', ZipEncoder().encode(zip));
  }

  /// 构造最小 CurseForge manifest.zip。
  String cfPack(int pid, int fid) {
    final manifest = jsonEncode({
      'name': 'CfReusePack',
      'version': '1.0.0',
      'minecraft': {
        'version': '1.20.1',
        'modLoaders': [
          {'id': 'forge-47.4.6', 'primary': true}
        ],
      },
      'files': [
        {'projectID': pid, 'fileID': fid, 'required': true}
      ],
      'overrides': 'overrides',
    });
    final zip = Archive()
      ..addFile(ArchiveFile(
        'manifest.json',
        utf8.encode(manifest).length,
        utf8.encode(manifest),
      ));
    return write('cf.zip', ZipEncoder().encode(zip));
  }

  CfLinkCache cfCache(int pid, int fid, String fileName, int size) {
    final path = '${tmp.path}${Platform.pathSeparator}cf_cache.json';
    File(path).writeAsStringSync(jsonEncode({
      'links': {
        '$pid:$fid': {
          'fileName': fileName,
          'url': 'https://example.invalid/$fileName',
          'size': size,
        },
      },
      'slugs': <String, String>{},
    }));
    return CfLinkCache(path);
  }

  group('mrpack 安装复用', () {
    test('目标已有同名 jar（汉化改写、大小不符）时保留，不重下', () async {
      final mc = Directory('${tmp.path}${Platform.pathSeparator}game')
        ..createSync(recursive: true);
      final jar = File('${mc.path}${Platform.pathSeparator}mods'
          '${Platform.pathSeparator}jei-1.20.1.jar')
        ..createSync(recursive: true)
        ..writeAsBytesSync([7, 7, 7]);
      final pack = mrpack([
        {
          'path': 'mods/jei-1.20.1.jar',
          'fileSize': 999,
          'hashes': {'sha1': _sha1},
          'downloads': <String>[],
        }
      ]);

      final (count, name) =
          await installModpack(pack, mc.path, requireVersion: false);

      expect(name, 'ReusePack');
      expect(jar.readAsBytesSync(), [7, 7, 7], reason: '汉化后的 jar 不能被覆盖');
      expect(count, 1);
    });

    test('目标为空时从汉化工作目录复制，不下载', () async {
      final mc = Directory('${tmp.path}${Platform.pathSeparator}game')
        ..createSync(recursive: true);
      final work = Directory('${tmp.path}${Platform.pathSeparator}work')
        ..createSync(recursive: true);
      File('${work.path}${Platform.pathSeparator}mods'
              '${Platform.pathSeparator}jei-1.20.1.jar')
        ..createSync(recursive: true)
        ..writeAsBytesSync([5, 5, 5]);
      final pack = mrpack([
        {
          'path': 'mods/jei-1.20.1.jar',
          'fileSize': 3,
          'hashes': {'sha1': _sha1},
          'downloads': <String>[],
        }
      ]);

      final (count, _) = await installModpack(
        pack,
        mc.path,
        requireVersion: false,
        reuseModRoots: [work.path],
      );

      final out = File('${mc.path}${Platform.pathSeparator}mods'
          '${Platform.pathSeparator}jei-1.20.1.jar');
      expect(out.existsSync(), isTrue);
      expect(out.readAsBytesSync(), [5, 5, 5]);
      expect(count, 1);
    });

    test('本地有同 Mod 但文件名只差加载器段时也能复用', () async {
      final mc = Directory('${tmp.path}${Platform.pathSeparator}game')
        ..createSync(recursive: true);
      File('${mc.path}${Platform.pathSeparator}mods'
              '${Platform.pathSeparator}jei-1.20.1-15.2.0.27.jar')
        ..createSync(recursive: true)
        ..writeAsBytesSync([6, 6, 6]);
      final pack = mrpack([
        {
          'path': 'mods/jei-1.20.1-forge-15.2.0.27.jar',
          'fileSize': 3,
          'hashes': {'sha1': _sha1},
          'downloads': <String>[],
        }
      ]);

      await installModpack(pack, mc.path, requireVersion: false);

      final out = File('${mc.path}${Platform.pathSeparator}mods'
          '${Platform.pathSeparator}jei-1.20.1-forge-15.2.0.27.jar');
      expect(out.existsSync(), isTrue);
      expect(out.readAsBytesSync(), [6, 6, 6]);
    });

    test('overrides 里的同名 jar 不覆盖目标已有文件', () async {
      final mc = Directory('${tmp.path}${Platform.pathSeparator}game')
        ..createSync(recursive: true);
      final jar = File('${mc.path}${Platform.pathSeparator}mods'
          '${Platform.pathSeparator}jei-1.20.1.jar')
        ..createSync(recursive: true)
        ..writeAsBytesSync([7, 7, 7]);
      final pack = mrpack(
        const [],
        overrides: {
          'mods/jei-1.20.1.jar': [9, 9, 9],
        },
      );

      await installModpack(pack, mc.path, requireVersion: false);

      expect(jar.readAsBytesSync(), [7, 7, 7], reason: 'overrides 不能抹掉汉化');
    });

    test('overrides 里的 config 仍会写入（只锁 mods 下的 jar）', () async {
      final mc = Directory('${tmp.path}${Platform.pathSeparator}game')
        ..createSync(recursive: true);
      final cfg = File('${mc.path}${Platform.pathSeparator}config'
          '${Platform.pathSeparator}a.toml');
      final pack = mrpack(
        const [],
        overrides: {
          'config/a.toml': [1, 2, 3],
        },
      );

      await installModpack(pack, mc.path, requireVersion: false);

      expect(cfg.existsSync(), isTrue);
      expect(cfg.readAsBytesSync(), [1, 2, 3]);
    });
  });

  group('CurseForge 安装复用', () {
    test('目标已有同名 jar 时不下载', () async {
      final mc = Directory('${tmp.path}${Platform.pathSeparator}game')
        ..createSync(recursive: true);
      final jar = File('${mc.path}${Platform.pathSeparator}mods'
          '${Platform.pathSeparator}jei-1.20.1.jar')
        ..createSync(recursive: true)
        ..writeAsBytesSync([8, 8, 8]);

      final (count, name) = await installModpack(
        cfPack(123, 456),
        mc.path,
        requireVersion: false,
        linkCache: cfCache(123, 456, 'jei-1.20.1.jar', 3),
      );

      expect(name, 'CfReusePack');
      expect(jar.readAsBytesSync(), [8, 8, 8]);
      expect(count, 1);
    });

    test('从汉化工作目录复制同名 jar', () async {
      final mc = Directory('${tmp.path}${Platform.pathSeparator}game')
        ..createSync(recursive: true);
      final work = Directory('${tmp.path}${Platform.pathSeparator}work')
        ..createSync(recursive: true);
      File('${work.path}${Platform.pathSeparator}mods'
              '${Platform.pathSeparator}jei-1.20.1.jar')
        ..createSync(recursive: true)
        ..writeAsBytesSync([4, 4, 4]);

      await installModpack(
        cfPack(123, 456),
        mc.path,
        requireVersion: false,
        linkCache: cfCache(123, 456, 'jei-1.20.1.jar', 3),
        reuseModRoots: [work.path],
      );

      final out = File('${mc.path}${Platform.pathSeparator}mods'
          '${Platform.pathSeparator}jei-1.20.1.jar');
      expect(out.existsSync(), isTrue);
      expect(out.readAsBytesSync(), [4, 4, 4]);
    });

    test('展平的 CF 包（汉化重打包产物）顶层文件也能安装', () async {
      final mc = Directory('${tmp.path}${Platform.pathSeparator}game')
        ..createSync(recursive: true);
      final manifest = jsonEncode({
        'name': 'FlattenedPack',
        'version': '1.0.0',
        'minecraft': {
          'version': '1.20.1',
          'modLoaders': [
            {'id': 'forge-47.4.0', 'primary': true}
          ],
        },
        'files': <dynamic>[],
        'overrides': 'overrides',
      });
      final zip = Archive()
        ..addFile(ArchiveFile(
          'manifest.json',
          utf8.encode(manifest).length,
          utf8.encode(manifest),
        ))
        ..addFile(ArchiveFile(
          'config/a.cfg',
          3,
          utf8.encode('abc'),
        ))
        ..addFile(ArchiveFile(
          'kubejs/startup.js',
          4,
          utf8.encode('test'),
        ))
        ..addFile(ArchiveFile(
          'mods/translated.jar',
          5,
          utf8.encode('jar!!'),
        ));
      final pack = write('flat.zip', ZipEncoder().encode(zip));

      await installModpack(pack, mc.path, requireVersion: false);

      expect(
        File('${mc.path}${Platform.pathSeparator}config${Platform.pathSeparator}a.cfg')
            .readAsStringSync(),
        'abc',
      );
      expect(
        File('${mc.path}${Platform.pathSeparator}kubejs${Platform.pathSeparator}startup.js')
            .readAsStringSync(),
        'test',
      );
      expect(
        File('${mc.path}${Platform.pathSeparator}mods${Platform.pathSeparator}translated.jar')
            .readAsStringSync(),
        'jar!!',
      );
    });
  });
}
