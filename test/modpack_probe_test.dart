/// 整合包 mod 数量探测：纯函数解析 zip 索引 + 探测器缓存/并发去重。
library;

import 'dart:convert';

import 'package:archive/archive.dart';
import 'package:mc_localizer_flutter/core/modpack_probe.dart';
import 'package:test/test.dart';

/// 构造一个 zip 字节：包含 [entries]（文件名 → 内容）。
List<int> _zip(Map<String, String> entries) {
  final archive = Archive();
  for (final e in entries.entries) {
    final bytes = utf8.encode(e.value);
    archive.addFile(ArchiveFile(e.key, bytes.length, bytes));
  }
  return ZipEncoder().encode(archive)!;
}

void main() {
  group('modCountFromZipBytes', () {
    test('Modrinth mrpack：读 modrinth.index.json 的 files 长度', () {
      final bytes = _zip({
        'modrinth.index.json': jsonEncode({
          'formatVersion': 1,
          'files': [
            {'path': 'mods/a.jar'},
            {'path': 'mods/b.jar'},
            {'path': 'mods/c.jar'},
          ],
        }),
        'overrides/options.txt': 'x',
      });
      expect(modCountFromZipBytes(bytes), 3);
    });

    test('CurseForge zip：读 manifest.json 的 files 长度', () {
      final bytes = _zip({
        'manifest.json': jsonEncode({
          'files': [
            {'projectID': 1},
            {'projectID': 2},
          ],
        }),
      });
      expect(modCountFromZipBytes(bytes), 2);
    });

    test('索引在子目录、大写文件名也能识别', () {
      final bytes = _zip({
        'pack/MODRINTH.INDEX.JSON': jsonEncode({
          'files': [
            {'path': 'a'},
          ],
        }),
      });
      expect(modCountFromZipBytes(bytes), 1);
    });

    test('无索引 / 坏 zip / files 非数组返回 null', () {
      expect(modCountFromZipBytes(_zip({'readme.txt': 'hi'})), isNull);
      expect(modCountFromZipBytes([1, 2, 3]), isNull);
      expect(
        modCountFromZipBytes(
          _zip({'modrinth.index.json': jsonEncode({'files': 'oops'})}),
        ),
        isNull,
      );
    });
  });

  group('modpackContentProbe：区分清单包与自带 mod 包', () {
    test('清单型 mrpack（mods 只在索引声明）不算自带 mod 文件夹', () {
      final bytes = _zip({
        'modrinth.index.json': jsonEncode({
          'files': [
            {'path': 'mods/a.jar'},
            {'path': 'mods/b.jar'},
          ],
        }),
      });
      final (hasMods, count) = modpackContentProbe(bytes);
      expect(hasMods, isFalse);
      expect(count, 1); // 只有一份清单文件
    });

    test('包内真实存在 mods/xxx.jar 才算自带 mod 文件夹', () {
      final bytes = _zip({
        'modrinth.index.json': jsonEncode({'files': []}),
        'mods/a.jar': 'jar-bytes',
        'mods/b.jar': 'jar-bytes',
        'config/options.txt': 'x',
      });
      final (hasMods, count) = modpackContentProbe(bytes);
      expect(hasMods, isTrue);
      expect(count, 4);
    });

    test('CurseForge 把 mod 放进 overrides/mods 也算自带', () {
      final bytes = _zip({
        'manifest.json': jsonEncode({'files': []}),
        'overrides/mods/a.jar': 'jar-bytes',
      });
      expect(modpackContentProbe(bytes).$1, isTrue);
    });

    test('坏 zip / 非 jar 的 mods 文件返回 false', () {
      expect(modpackContentProbe([1, 2, 3]).$1, isFalse);
      expect(
        modpackContentProbe(_zip({'mods/readme.txt': 'x'})).$1,
        isFalse,
      );
    });
  });

  group('ModpackProbe 缓存与镜像', () {
    test('同一 key 只下载一次，命中缓存不再请求', () async {
      var calls = 0;
      final probe = ModpackProbe(
        fetcher: (url) async {
          calls++;
          return _zip({
            'modrinth.index.json': jsonEncode({
              'files': [
                {'path': 'a'},
              ],
            }),
          });
        },
      );
      expect(await probe.probe('v1', 'https://x/a.mrpack'), 1);
      expect(await probe.probe('v1', 'https://x/a.mrpack'), 1);
      expect(calls, 1);
    });

    test('下载失败缓存 null，不重复请求', () async {
      var calls = 0;
      final probe = ModpackProbe(
        fetcher: (_) async {
          calls++;
          throw Exception('network down');
        },
      );
      expect(await probe.probe('v2', 'https://x/b.mrpack'), isNull);
      expect(await probe.probe('v2', 'https://x/b.mrpack'), isNull);
      expect(calls, 1);
    });

    test('镜像地址替换 forgecdn', () {
      expect(
        ModpackProbe.mirrorUrl('https://media.forgecdn.net/files/a.zip'),
        'https://mod.mcimirror.top/files/a.zip',
      );
      expect(
        ModpackProbe.mirrorUrl('https://cdn.modrinth.com/a.mrpack'),
        'https://cdn.modrinth.com/a.mrpack',
      );
    });
  });
}
