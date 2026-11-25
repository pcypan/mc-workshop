// 批量还原撤销回归：批量还原是移动语义（备份被消耗），撤销必须用快照
// 把汉化字节写回原文件、把原版字节写回「实际备份路径」（含 .disabled.N/.backup）。
import 'dart:convert';
import 'dart:io';

import 'package:mc_localizer_flutter/core/jar_utils.dart';
import 'package:test/test.dart';

void main() {
  late Directory tmp;
  late String jarA;
  late String jarB;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('undo_restore_batch');
    jarA = '${tmp.path}${Platform.pathSeparator}modA.jar';
    jarB = '${tmp.path}${Platform.pathSeparator}modB.jar';
    File(jarA).writeAsStringSync('original-A');
    File(jarB).writeAsStringSync('original-B');
  });

  tearDown(() {
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  });

  test('undoRestoreBatch 恢复两个 jar 的汉化字节与各自备份', () {
    // 模拟汉化后的 jar + 各自备份（A 用 .disabled，B 用 .disabled.2）
    File(jarA).writeAsStringSync('localized-A');
    File(jarB).writeAsStringSync('localized-B');
    final backupA = '$jarA.disabled';
    final backupB = '$jarB.disabled.2';
    File(backupA).writeAsStringSync('original-A');
    File(backupB).writeAsStringSync('original-B');

    // 还原：备份移到原名（备份被消耗）
    restoreBackup(jarA);
    restoreBackup(jarB);
    expect(File(jarA).readAsStringSync(), 'original-A');
    expect(File(backupA).existsSync(), isFalse);
    expect(File(backupB).existsSync(), isFalse);

    // 用还原前的快照撤销
    final snapshots = <String, UndoRestoreEntry>{
      jarA: UndoRestoreEntry(backupA, utf8Of('localized-A')),
      jarB: UndoRestoreEntry(backupB, utf8Of('localized-B')),
    };
    final undone = undoRestoreBatch(snapshots);
    expect(undone, 2);
    expect(File(jarA).readAsStringSync(), 'localized-A');
    expect(File(jarB).readAsStringSync(), 'localized-B');
    // 备份回到各自原本路径（含序号备份）
    expect(File(backupA).readAsStringSync(), 'original-A');
    expect(File(backupB).readAsStringSync(), 'original-B');
  });

  test('单项失败不影响其余项', () {
    File(jarA).writeAsStringSync('localized-A');
    File(jarB).writeAsStringSync('localized-B');
    final backupA = '$jarA.disabled';
    final backupB = '$jarB.disabled';
    File(backupA).writeAsStringSync('original-A');
    File(backupB).writeAsStringSync('original-B');
    restoreBackup(jarA);
    restoreBackup(jarB);

    // jarA 的备份路径指向一个不可能写成功的目录，单项失败
    final snapshots = <String, UndoRestoreEntry>{
      jarA: UndoRestoreEntry(
        '${tmp.path}${Platform.pathSeparator}nonexistent${Platform.pathSeparator}x.disabled',
        utf8Of('localized-A'),
      ),
      jarB: UndoRestoreEntry(backupB, utf8Of('localized-B')),
    };
    final undone = undoRestoreBatch(snapshots);
    expect(undone, 1);
    expect(File(jarB).readAsStringSync(), 'localized-B');
    expect(File(backupB).readAsStringSync(), 'original-B');
  });
}

List<int> utf8Of(String s) => utf8.encode(s);
