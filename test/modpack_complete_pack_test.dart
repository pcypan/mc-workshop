// 「补充为完整包」的路径与有效期判定回归：
// - 完整包与原包同目录、统一 .zip、名字加「_完整包」
// - 工作目录里有比完整包更新的文件时，必须判定为过期（否则会漏掉新补的 Mod）
// - 完整包缺失 / 空文件一律视为过期
import 'dart:io';

import 'package:mc_localizer_flutter/core/modpack.dart';
import 'package:test/test.dart';

void main() {
  final sep = Platform.pathSeparator;

  group('modpackCompletePackPath', () {
    test('zip 包在原名后加 _完整包，统一出 zip', () {
      expect(
        modpackCompletePackPath('D:\\packs\\终焉决斗.zip'),
        'D:\\packs\\终焉决斗_完整包.zip',
      );
    });

    test('mrpack 也出 zip（完整包含全部实际文件）', () {
      expect(
        modpackCompletePackPath('D:\\packs\\foo.mrpack'),
        'D:\\packs\\foo_完整包.zip',
      );
    });

    test('没有扩展名时直接追加后缀', () {
      expect(
        modpackCompletePackPath('D:\\packs\\bar'),
        'D:\\packs\\bar_完整包.zip',
      );
    });
  });

  group('modpackCompletePackOutputPath', () {
    late Directory tmp;

    setUp(() {
      tmp = Directory.systemTemp.createTempSync('mc_complete_path_');
    });

    tearDown(() {
      if (tmp.existsSync()) tmp.deleteSync(recursive: true);
    });

    test('源目录可写时优先落在源包旁边', () {
      final pack = '${tmp.path}${sep}demo.zip';
      File(pack).writeAsStringSync('x');
      expect(
        modpackCompletePackOutputPath(pack, fallbackDir: '${tmp.path}${sep}data'),
        '${tmp.path}${sep}demo_完整包.zip',
      );
    });
  });

  group('isCompletePackUpToDate', () {
    late Directory tmp;
    late Directory work;

    setUp(() {
      tmp = Directory.systemTemp.createTempSync('mc_complete_fresh_');
      work = Directory('${tmp.path}${sep}work')..createSync();
      Directory('${work.path}${sep}mods').createSync();
    });

    tearDown(() {
      if (tmp.existsSync()) tmp.deleteSync(recursive: true);
    });

    test('完整包不存在 → 过期', () {
      expect(
        isCompletePackUpToDate('${tmp.path}${sep}nope.zip', work.path),
        isFalse,
      );
    });

    test('完整包比工作目录内容新 → 可复用', () {
      final jar = File('${work.path}${sep}mods${sep}a.jar')..writeAsStringSync('jar');
      jar.setLastModifiedSync(DateTime.now().subtract(const Duration(hours: 2)));
      final zip = File('${tmp.path}${sep}pack_完整包.zip')..writeAsStringSync('zip');
      zip.setLastModifiedSync(DateTime.now().subtract(const Duration(hours: 1)));
      expect(isCompletePackUpToDate(zip.path, work.path), isTrue);
    });

    test('工作目录有更新的文件（刚补下的 Mod）→ 过期', () {
      final zip = File('${tmp.path}${sep}pack_完整包.zip')..writeAsStringSync('zip');
      zip.setLastModifiedSync(DateTime.now().subtract(const Duration(hours: 2)));
      final fresh = File('${work.path}${sep}mods${sep}new.jar')
        ..writeAsStringSync('jar');
      fresh.setLastModifiedSync(DateTime.now().subtract(const Duration(minutes: 5)));
      expect(isCompletePackUpToDate(zip.path, work.path), isFalse);
    });

    test('空文件不算有效完整包', () {
      final zip = File('${tmp.path}${sep}empty_完整包.zip')..writeAsStringSync('');
      expect(isCompletePackUpToDate(zip.path, work.path), isFalse);
    });
  });
}
