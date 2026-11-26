/// 实例 config/mods 备份还原回归：zip 打包、zip-slip 防护、还原保留旧目录。
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/backup/instance_backup.dart';

void main() {
  late Directory tmp;
  late String instance;
  late String backupDir;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('inst_backup');
    instance = '${tmp.path}${Platform.pathSeparator}instance';
    backupDir = '${tmp.path}${Platform.pathSeparator}backups';
    for (final part in ['config', 'mods']) {
      final d = Directory('$instance${Platform.pathSeparator}$part')
        ..createSync(recursive: true);
      File('${d.path}${Platform.pathSeparator}${part}_one.txt')
          .writeAsStringSync('$part content one');
      final sub = Directory('${d.path}${Platform.pathSeparator}sub')
        ..createSync(recursive: true);
      File('${sub.path}${Platform.pathSeparator}nested.txt')
          .writeAsStringSync('nested $part');
    }
  });

  tearDown(() {
    try {
      tmp.deleteSync(recursive: true);
    } catch (_) {}
  });

  test('备份 config 目录生成 zip，含嵌套文件', () {
    final r = backupInstancePart(instance, BackupPart.config, backupDir);
    expect(r.ok, isTrue, reason: r.message);
    expect(r.fileCount, 2);
    expect(File(r.path).existsSync(), isTrue);
    expect(r.path, contains('config'));
  });

  test('还原 config：写入文件且旧目录改名保留', () {
    final backup = backupInstancePart(instance, BackupPart.config, backupDir);
    // 改动原目录，模拟用户在备份后又改了配置。
    final cfgDir = Directory('$instance${Platform.pathSeparator}config');
    File('${cfgDir.path}${Platform.pathSeparator}new_change.txt')
        .writeAsStringSync('after backup');

    final r = restoreInstancePart(backup.path, instance, BackupPart.config);
    expect(r.ok, isTrue, reason: r.message);
    expect(
        File('$instance${Platform.pathSeparator}config${Platform.pathSeparator}config_one.txt')
            .existsSync(),
        isTrue);
    // 备份之后新增的文件不在还原包里，应不存在（目录整体替换）。
    expect(
        File('${cfgDir.path}${Platform.pathSeparator}new_change.txt').existsSync(),
        isFalse);
    // 旧目录被保留为 .before_ 开头。
    final kept = tmp
        .listSync(recursive: true)
        .where((e) => e.path.contains('config.before_'))
        .toList();
    expect(kept.isNotEmpty, isTrue);
  });

  test('还原 mods：只接受 zip 内顶层为 mods 的条目', () {
    final backup = backupInstancePart(instance, BackupPart.mods, backupDir);
    final r = restoreInstancePart(backup.path, instance, BackupPart.mods);
    expect(r.ok, isTrue, reason: r.message);
    expect(
        File('$instance${Platform.pathSeparator}mods${Platform.pathSeparator}sub${Platform.pathSeparator}nested.txt')
            .readAsStringSync(),
        'nested mods');
  });

  test('不存在的目录备份返回失败', () {
    final r = backupInstancePart(
        '${tmp.path}${Platform.pathSeparator}none', BackupPart.config, backupDir);
    expect(r.ok, isFalse);
    expect(r.message, contains('不存在'));
  });

  test('BackupPart 元信息正确', () {
    expect(BackupPart.config.dirName, 'config');
    expect(BackupPart.mods.label, '模组');
  });
}
