// 交互优化回归：UI 里搬进 isolate 的重活必须可跨 isolate 发送且结果正确。
// 这些调用与 mod_health_tab / saves_tab / ftb_quests_tab / patchouli_tab /
// settings_tab 里的顶层包装函数形式一致——闭包只捕获基础类型/可发送数据类。
import 'dart:io';
import 'dart:isolate';

import 'package:mc_localizer_flutter/core/ftb_quests.dart';
import 'package:mc_localizer_flutter/core/mod_health.dart';
import 'package:mc_localizer_flutter/core/backup/saves_manager.dart';
import 'package:mc_localizer_flutter/core/backup/snapshot_manager.dart';
import 'package:test/test.dart';

void main() {
  test('Mod 体检在 isolate 里产出可发送报告', () async {
    final report = await Isolate.run(() => analyzeMods(
          const [
            HealthMod(
              fileName: 'jei.jar',
              path: '/mods/jei.jar',
              enabled: true,
              modId: 'jei',
              modName: 'JEI',
              loaderKind: 'Fabric',
            ),
          ],
          mcVersion: '1.20.1',
          loader: 'Fabric',
        ));
    expect(report.enabledMods, 1);
    expect(report.healthy, isTrue);
  });

  test('存档备份→还原在 isolate 里闭环可发送', () async {
    final tmp = Directory.systemTemp.createTempSync('iso_saves_test');
    final mcDir = '${tmp.path}${Platform.pathSeparator}.minecraft';
    final world = Directory(
        '$mcDir${Platform.pathSeparator}saves${Platform.pathSeparator}World')
      ..createSync(recursive: true);
    File('${world.path}${Platform.pathSeparator}level.dat')
        .writeAsBytesSync([1, 2, 3]);
    final save = listSaves(mcDir).single;
    final backupDir = '${tmp.path}${Platform.pathSeparator}backups';

    final (zip, msg) =
        await Isolate.run(() => backupSave(save, backupDir));
    expect(zip, isNotNull, reason: msg);

    File('${world.path}${Platform.pathSeparator}level.dat')
        .writeAsBytesSync([9, 9, 9]);
    final (restoreMsg, result) =
        await Isolate.run(() => restoreSave(zip!, mcDir));
    expect(result.ok, isTrue, reason: restoreMsg);
    expect(result.previousKeptAs, isNotEmpty);
    try {
      tmp.deleteSync(recursive: true);
    } catch (_) {}
  });

  test('FTB 扫描在 isolate 里可发送结果', () async {
    final tmp = Directory.systemTemp.createTempSync('iso_ftb_test');
    final quests = Directory(
        '${tmp.path}${Platform.pathSeparator}config${Platform.pathSeparator}ftbquests${Platform.pathSeparator}quests')
      ..createSync(recursive: true);
    File('${quests.path}${Platform.pathSeparator}chapter.snbt')
        .writeAsStringSync('title: "Chapter One"\n');
    final result = await Isolate.run(() => scanFtbQuests(tmp.path));
    expect(result.files, isNotEmpty);
    expect(result.totalTexts, greaterThan(0));
    try {
      tmp.deleteSync(recursive: true);
    } catch (_) {}
  });

  test('快照清理计划在 isolate 里可发送并执行', () async {
    final tmp = Directory.systemTemp.createTempSync('iso_snap_test');
    final f = File('${tmp.path}${Platform.pathSeparator}old-backup.zip')
      ..writeAsBytesSync([1, 2, 3]);
    final plan = SnapshotCleanupPlan(
      toDelete: [
        SnapshotFile(f.path, 'old-backup.zip', 3, DateTime.now()),
      ],
      freedBytes: 3,
      keptByRule: const {},
    );
    final n = await Isolate.run(() => applySnapshotCleanup(plan));
    expect(n, 1);
    expect(File(f.path).existsSync(), isFalse);
    try {
      tmp.deleteSync(recursive: true);
    } catch (_) {}
  });
}
