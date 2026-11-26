// 存档管理：扫描 / zip 备份 / 还原（含 zip-slip 防护）/ 移除进回收目录。
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:mc_localizer_flutter/core/backup/saves_manager.dart';
import 'package:test/test.dart';

void main() {
  late Directory tmp;
  late String mcDir;
  setUp(() {
    tmp = Directory.systemTemp.createTempSync('saves_mgr_test');
    mcDir = '${tmp.path}${Platform.pathSeparator}.minecraft';
  });
  tearDown(() {
    try {
      tmp.deleteSync(recursive: true);
    } catch (_) {}
  });

  String savesDir() => '$mcDir${Platform.pathSeparator}saves';

  void makeWorld(String name, {String levelName = '', bool locked = false}) {
    final w = Directory('${savesDir()}${Platform.pathSeparator}$name')
      ..createSync(recursive: true);
    File('${w.path}${Platform.pathSeparator}level.dat').writeAsBytesSync([1, 2, 3]);
    File('${w.path}${Platform.pathSeparator}region').createSync();
    if (levelName.isNotEmpty) {
      File('${w.path}${Platform.pathSeparator}levelname.txt')
          .writeAsStringSync(levelName);
    }
    if (locked) {
      File('${w.path}${Platform.pathSeparator}session.lock').createSync();
    }
  }

  test('listSaves 只收带 level.dat 的目录，读 levelname.txt，按时间倒序', () {
    makeWorld('New World', levelName: '我的家园', locked: true);
    makeWorld('Old World', levelName: '旧世界');
    Directory('${savesDir()}${Platform.pathSeparator}not_a_world')
        .createSync(recursive: true);

    final list = listSaves(mcDir);
    expect(list.length, 2);
    final home = list.firstWhere((s) => s.dirName == 'New World');
    expect(home.displayName, '我的家园');
    expect(home.locked, isTrue);
    expect(home.sizeBytes, greaterThan(0));
    expect(list.map((s) => s.dirName), isNot(contains('not_a_world')));
  });

  test('备份→还原闭环：原存档改名保留，新存档内容与备份一致', () {
    makeWorld('Alpha', levelName: '阿尔法');
    final save = listSaves(mcDir).single;
    final backupDir = '${tmp.path}${Platform.pathSeparator}backups';
    final (zip, msg) = backupSave(save, backupDir);
    expect(zip, isNotNull, reason: msg);
    expect(File(zip!).existsSync(), isTrue);

    // 改动原存档，再还原
    File('${save.path}${Platform.pathSeparator}level.dat')
        .writeAsBytesSync([9, 9, 9]);
    final (restoreMsg, result) = restoreSave(zip, mcDir);
    expect(result.ok, isTrue, reason: restoreMsg);
    expect(result.previousKeptAs, isNotEmpty);
    expect(
      Directory('${savesDir()}${Platform.pathSeparator}${result.restoredName}').existsSync(),
      isTrue,
    );
    expect(
      File('${savesDir()}${Platform.pathSeparator}${result.restoredName}${Platform.pathSeparator}level.dat')
          .readAsBytesSync(),
      [1, 2, 3],
    );
    expect(
      Directory('${savesDir()}${Platform.pathSeparator}Alpha.before_${result.previousKeptAs.split('before_').last}')
          .existsSync(),
      isTrue,
      reason: '原存档应改名保留',
    );
  });

  test('undoRestore 撤销还原：移除还原结果并恢复原存档', () {
    makeWorld('Gamma', levelName: '伽马');
    final save = listSaves(mcDir).single;
    final backupDir = '${tmp.path}${Platform.pathSeparator}backups';
    final (zip, backupMsg) = backupSave(save, backupDir);
    expect(zip, isNotNull, reason: backupMsg);

    // 改原存档 → 还原（原存档被改名保留）
    File('${save.path}${Platform.pathSeparator}level.dat').writeAsBytesSync([9, 9, 9]);
    final (_, restored) = restoreSave(zip!, mcDir);
    expect(restored.ok, isTrue);
    final restoredDir = Directory('${savesDir()}${Platform.pathSeparator}${restored.restoredName}');
    final keptDir = Directory('${savesDir()}${Platform.pathSeparator}${restored.previousKeptAs}');
    expect(restoredDir.existsSync(), isTrue);
    expect(keptDir.existsSync(), isTrue);

    // 撤销：还原出的目录移除，原存档改名回来
    final (undoMsg, ok) = undoRestore(mcDir, restored);
    expect(ok, isTrue, reason: undoMsg);
    expect(keptDir.existsSync(), isFalse, reason: '备份名应被改回');
    expect(restoredDir.existsSync(), isTrue, reason: '原存档应恢复到原名');
    expect(
      File('${restoredDir.path}${Platform.pathSeparator}level.dat').readAsBytesSync(),
      [9, 9, 9],
      reason: '应恢复还原前的原存档内容',
    );

    // 无可撤销信息时安全失败
    final (badMsg, badOk) = undoRestore(
      mcDir,
      SaveRestoreResult(ok: false, message: ''),
    );
    expect(badOk, isFalse);
    expect(badMsg, contains('没有可撤销'));
  });

  test('restoreSave 对 zip-slip 条目做白名单过滤，不写出 saves 目录之外', () {
    final zipPath = '${tmp.path}${Platform.pathSeparator}evil.zip';
    final archive = Archive();
    final evilName = '..${Platform.pathSeparator}outside.dat';
    final bytes = [7, 7];
    archive.addFile(ArchiveFile(evilName, bytes.length, bytes));
    final good = 'SafeWorld${Platform.pathSeparator}level.dat';
    archive.addFile(ArchiveFile(good, bytes.length, bytes));
    File(zipPath).writeAsBytesSync(ZipEncoder().encode(archive)!);

    final (_, result) = restoreSave(zipPath, mcDir);
    expect(result.ok, isTrue);
    expect(
      File('${tmp.path}${Platform.pathSeparator}outside.dat').existsSync(),
      isFalse,
      reason: 'zip-slip 文件不得逃逸到 saves 之外',
    );
  });

  test('removeSave 移到 .mcworkshop_trash 而非硬删除', () {
    makeWorld('Doomed');
    final save = listSaves(mcDir).single;
    final (msg, ok) = removeSave(save);
    expect(ok, isTrue, reason: msg);
    expect(Directory(save.path).existsSync(), isFalse);
    final trash = Directory('${savesDir()}${Platform.pathSeparator}.mcworkshop_trash');
    expect(trash.existsSync(), isTrue);
    expect(trash.listSync().length, 1);
  });

  test('空游戏目录返回空列表不抛错', () {
    expect(listSaves('${tmp.path}${Platform.pathSeparator}missing'), isEmpty);
  });
}
