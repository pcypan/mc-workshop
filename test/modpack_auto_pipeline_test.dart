// 「放入即一键汉化」流水线：zip 识别推断 + 自动解包目录 + 默认输出路径。
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:mc_localizer_flutter/core/modpack.dart';
import 'package:test/test.dart';

List<int> _zip(Map<String, String> entries) {
  final archive = Archive();
  for (final e in entries.entries) {
    final bytes = utf8.encode(e.value);
    archive.addFile(ArchiveFile(e.key, bytes.length, bytes));
  }
  return ZipEncoder().encode(archive)!;
}

void main() {
  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('mp_auto'));
  tearDown(() {
    try {
      tmp.deleteSync(recursive: true);
    } catch (_) {}
  });

  group('detectModpack 普通 zip', () {
    test('无索引 zip 也能识别，并从 mods/ 推断 mod 数量与包名', () {
      final p = '${tmp.path}${Platform.pathSeparator}MyPack.zip';
      File(p).writeAsBytesSync(_zip({
        'mods/a.jar': 'x',
        'mods/b.jar': 'x',
        'overrides/mods/c.jar': 'x',
        'config/options.txt': 'x',
      }));
      final info = detectModpack(p);
      expect(info.ok, isTrue, reason: info.error);
      expect(info.kind, ModpackKind.zip);
      expect(info.modCount, 3);
      expect(info.name, 'MyPack');
    });

    test('索引型 mrpack 仍走索引统计，不被推断覆盖', () {
      final p = '${tmp.path}${Platform.pathSeparator}indexed.mrpack';
      File(p).writeAsBytesSync(_zip({
        mrpackIndex: jsonEncode({
          'name': '索引包',
          'files': [
            {'path': 'mods/a.jar'},
            {'path': 'mods/b.jar'},
          ],
        }),
      }));
      final info = detectModpack(p);
      expect(info.ok, isTrue, reason: info.error);
      expect(info.kind, ModpackKind.mrpack);
      expect(info.name, '索引包');
      expect(info.modCount, 2);
    });

    test('坏文件给出明确错误而不是崩溃', () {
      final p = '${tmp.path}${Platform.pathSeparator}bad.zip';
      File(p).writeAsBytesSync([1, 2, 3, 4]);
      final info = detectModpack(p);
      expect(info.ok, isFalse);
      expect(info.error, contains('zip'));
    });
  });

  group('unpackModpack zip', () {
    test('普通 zip 流式解包成功，mods jar 落盘', () {
      final p = '${tmp.path}${Platform.pathSeparator}src.zip';
      File(p).writeAsBytesSync(_zip({'mods/a.jar': 'jar-bytes'}));
      final out = '${tmp.path}${Platform.pathSeparator}out';
      final (_, msg, stats) = unpackModpack(p, out);
      expect(stats.files, 1, reason: msg);
      expect(
        File('$out${Platform.pathSeparator}mods${Platform.pathSeparator}a.jar')
            .existsSync(),
        isTrue,
      );
    });
  });

  group('自动工作目录与输出路径', () {
    test('工作目录在数据目录下，包名做安全化处理', () {
      final d = modpackWorkDir('/data', 'ATM10/坏:名字');
      expect(d, contains('modpack_work'));
      expect(d.endsWith('ATM10_坏_名字'), isTrue, reason: d);
    });

    test('默认输出路径与原始包同目录、带 _汉化 后缀', () {
      final src = '${tmp.path}${Platform.pathSeparator}MyPack.mrpack';
      final out = modpackLocalizedOutputPath(src, ModpackKind.mrpack);
      expect(out, '${tmp.path}${Platform.pathSeparator}MyPack_汉化.mrpack');
      final cf = modpackLocalizedOutputPath(
        '${tmp.path}${Platform.pathSeparator}CF.zip',
        ModpackKind.curseforge,
      );
      expect(cf, '${tmp.path}${Platform.pathSeparator}CF_汉化.zip');
      final plain = modpackLocalizedOutputPath(
        '${tmp.path}${Platform.pathSeparator}Plain.zip',
        ModpackKind.zip,
      );
      expect(plain, '${tmp.path}${Platform.pathSeparator}Plain_汉化.zip');
    });
  });
}
