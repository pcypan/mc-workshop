/// safe_fs：删除后置校验的基础行为。
///
/// 「删不掉」的真实成因（安全软件的文档保护会静默吞掉删除）无法在单测里
/// 复现——那需要内核过滤驱动。这里覆盖可验证的部分：正常删除、幂等、
/// 目录树、以及 DeleteReport 的结论文案。
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/safe_fs.dart';

void main() {
  late Directory tmp;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('safe_fs_test');
  });

  tearDown(() {
    try {
      if (tmp.existsSync()) tmp.deleteSync(recursive: true);
    } catch (_) {}
  });

  test('删文件：真实文件被删掉并报 deleted', () {
    final f = File('${tmp.path}${Platform.pathSeparator}a.jar')
      ..writeAsStringSync('x');
    expect(f.existsSync(), isTrue);

    expect(deleteFileVerified(f.path), DeleteOutcome.deleted);
    expect(f.existsSync(), isFalse);
  });

  test('删文件：本来就不存在也算 deleted（幂等）', () {
    final p = '${tmp.path}${Platform.pathSeparator}never.jar';
    expect(deleteFileVerified(p), DeleteOutcome.deleted);
  });

  test('删目录树：递归清空', () {
    final d = Directory('${tmp.path}${Platform.pathSeparator}work')
      ..createSync();
    Directory('${d.path}${Platform.pathSeparator}mods').createSync();
    File('${d.path}${Platform.pathSeparator}mods${Platform.pathSeparator}b.jar')
        .writeAsStringSync('y');

    expect(deleteTreeVerified(d.path), DeleteOutcome.deleted);
    expect(d.existsSync(), isFalse);
  });

  test('DeleteReport：全删成功时无提示文案', () {
    final r = DeleteReport();
    r.add('a', DeleteOutcome.deleted);
    r.add('b', DeleteOutcome.deleted);
    expect(r.allOk, isTrue);
    expect(r.describe(), isNull);
  });

  test('DeleteReport：被拦截时点名文件并给出处置建议', () {
    final r = DeleteReport();
    r.add('C:/x/good.jar', DeleteOutcome.deleted);
    r.add('D:/packs/bad.zip', DeleteOutcome.blocked);

    expect(r.allOk, isFalse);
    final msg = r.describe(action: '清理')!;
    expect(msg, contains('部分失败'));
    expect(msg, contains('bad.zip'));
    expect(msg, contains('安全软件'));
    expect(r.blocked, ['D:/packs/bad.zip']);
  });

  test('DeleteReport：改名隔离单独说明，不算失败', () {
    final r = DeleteReport();
    r.add('D:/packs/q.zip', DeleteOutcome.renamedAside);

    expect(r.allOk, isTrue);
    final msg = r.describe()!;
    expect(msg, contains('改名隔离'));
    expect(msg, contains('.deleted-'));
  });

  test('批量删文件：统计数量与失败清单', () {
    final a = File('${tmp.path}${Platform.pathSeparator}a.txt')
      ..writeAsStringSync('a');
    final b = File('${tmp.path}${Platform.pathSeparator}b.txt')
      ..writeAsStringSync('b');

    final report = deleteFilesVerified([a.path, b.path]);
    expect(report.deleted, 2);
    expect(report.total, 2);
    expect(report.failed, 0);
  });
}
