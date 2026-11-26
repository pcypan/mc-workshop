/// 各耗时任务的 isolate 入口，集中放在顶层供 `startCancellable` 使用。
///
/// `Isolate.spawn` 要求顶层/静态函数；这些 entrypoint 只做「拆参数 → 调
/// core 函数 → 回传 IsoResult」的薄封装，业务仍在各自 core 模块。
library;

import 'dart:isolate';

import 'cancellable_isolate.dart';
import 'ftb_quests.dart';
import 'hardcoded_scan.dart';
import 'backup/instance_backup.dart';
import 'patchouli_books.dart';
import 'backup/saves_manager.dart';
import 'backup/snapshot_manager.dart';

// ---------------------------------------------------------------- 硬编码扫描

typedef _ScanHardcodedArgs = ({
  String path,
  HardcodedScanOptions options,
});

void _entryScanHardcoded((SendPort, _ScanHardcodedArgs) msg) {
  final (port, a) = msg;
  try {
    port.send(IsoResult.value(scanHardcoded(a.path, options: a.options)));
  } catch (e) {
    port.send(IsoResult.error(e.toString()));
  }
}

Future<CancellableTask<HardcodedScanResult>> scanHardcodedCancellable(
  String path,
  HardcodedScanOptions options,
) =>
    startCancellable<HardcodedScanResult, _ScanHardcodedArgs>(
      _entryScanHardcoded,
      (path: path, options: options),
      label: '扫描硬编码文本',
    );

// ---------------------------------------------------------------- 硬编码回写

typedef _ApplyHardcodedArgs = ({
  String path,
  List<HardcodedHit> selected,
  Map<String, String> translations,
  Map<String, String> glossary,
  bool preview,
  bool createBackup,
});

void _entryApplyHardcoded((SendPort, _ApplyHardcodedArgs) msg) {
  final (port, a) = msg;
  try {
    port.send(IsoResult.value(applyHardcodedRewrites(
      a.path,
      a.selected,
      a.translations,
      glossary: a.glossary,
      preview: a.preview,
      createBackup: a.createBackup,
    )));
  } catch (e) {
    port.send(IsoResult.error(e.toString()));
  }
}

Future<CancellableTask<HardcodedApplyResult>> applyHardcodedCancellable(
  String path,
  List<HardcodedHit> selected,
  Map<String, String> translations, {
  required Map<String, String> glossary,
  required bool preview,
  required bool createBackup,
}) =>
    startCancellable<HardcodedApplyResult, _ApplyHardcodedArgs>(
      _entryApplyHardcoded,
      (
        path: path,
        selected: selected,
        translations: translations,
        glossary: glossary,
        preview: preview,
        createBackup: createBackup,
      ),
      label: '回写硬编码翻译',
    );

// ---------------------------------------------------------------- FTB 扫描

void _entryScanFtb((SendPort, String) msg) {
  final (port, dir) = msg;
  try {
    port.send(IsoResult.value(scanFtbQuests(dir)));
  } catch (e) {
    port.send(IsoResult.error(e.toString()));
  }
}

Future<CancellableTask<FtbQuestScanResult>> scanFtbCancellable(String dir) =>
    startCancellable<FtbQuestScanResult, String>(
      _entryScanFtb,
      dir,
      label: '扫描 FTB 任务文本',
    );

// ---------------------------------------------------------------- Patchouli 扫描

void _entryScanPatchouli((SendPort, String) msg) {
  final (port, jarPath) = msg;
  try {
    port.send(IsoResult.value(scanPatchouliBooks(jarPath)));
  } catch (e) {
    port.send(IsoResult.error(e.toString()));
  }
}

Future<CancellableTask<PatchouliScanResult>> scanPatchouliCancellable(
        String jarPath) =>
    startCancellable<PatchouliScanResult, String>(
      _entryScanPatchouli,
      jarPath,
      label: '扫描 Patchouli 手册',
    );

// ---------------------------------------------------------------- 存档备份/还原

typedef _BackupSaveArgs = ({SaveInfo save, String backupDir});

void _entryBackupSave((SendPort, _BackupSaveArgs) msg) {
  final (port, a) = msg;
  try {
    port.send(IsoResult.value(backupSave(a.save, a.backupDir)));
  } catch (e) {
    port.send(IsoResult.error(e.toString()));
  }
}

Future<CancellableTask<(String?, String)>> backupSaveCancellable(
  SaveInfo save,
  String backupDir,
) =>
    startCancellable<(String?, String), _BackupSaveArgs>(
      _entryBackupSave,
      (save: save, backupDir: backupDir),
      label: '备份存档',
    );

typedef _RestoreSaveArgs = ({String zipPath, String minecraftDir});

void _entryRestoreSave((SendPort, _RestoreSaveArgs) msg) {
  final (port, a) = msg;
  try {
    port.send(IsoResult.value(restoreSave(a.zipPath, a.minecraftDir)));
  } catch (e) {
    port.send(IsoResult.error(e.toString()));
  }
}

Future<CancellableTask<(String, SaveRestoreResult)>> restoreSaveCancellable(
  String zipPath,
  String minecraftDir,
) =>
    startCancellable<(String, SaveRestoreResult), _RestoreSaveArgs>(
      _entryRestoreSave,
      (zipPath: zipPath, minecraftDir: minecraftDir),
      label: '还原存档',
    );

// ---------------------------------------------------------------- 配置/模组备份还原

typedef _BackupPartArgs = ({
  String dir,
  BackupPart part,
  String backupDir,
});

void _entryBackupPart((SendPort, _BackupPartArgs) msg) {
  final (port, a) = msg;
  try {
    port.send(IsoResult.value(backupInstancePart(a.dir, a.part, a.backupDir)));
  } catch (e) {
    port.send(IsoResult.error(e.toString()));
  }
}

Future<CancellableTask<InstanceBackupResult>> backupPartCancellable(
  String dir,
  BackupPart part,
  String backupDir,
) =>
    startCancellable<InstanceBackupResult, _BackupPartArgs>(
      _entryBackupPart,
      (dir: dir, part: part, backupDir: backupDir),
      label: '备份实例配置',
    );

typedef _RestorePartArgs = ({String zipPath, String dir, BackupPart part});

void _entryRestorePart((SendPort, _RestorePartArgs) msg) {
  final (port, a) = msg;
  try {
    port.send(IsoResult.value(restoreInstancePart(a.zipPath, a.dir, a.part)));
  } catch (e) {
    port.send(IsoResult.error(e.toString()));
  }
}

Future<CancellableTask<InstanceBackupResult>> restorePartCancellable(
  String zipPath,
  String dir,
  BackupPart part,
) =>
    startCancellable<InstanceBackupResult, _RestorePartArgs>(
      _entryRestorePart,
      (zipPath: zipPath, dir: dir, part: part),
      label: '还原实例配置',
    );

// ---------------------------------------------------------------- 快照清理

void _entryCleanSnapshots((SendPort, SnapshotCleanupPlan) msg) {
  final (port, plan) = msg;
  try {
    port.send(IsoResult.value(applySnapshotCleanup(plan)));
  } catch (e) {
    port.send(IsoResult.error(e.toString()));
  }
}

Future<CancellableTask<int>> cleanSnapshotsCancellable(
        SnapshotCleanupPlan plan) =>
    startCancellable<int, SnapshotCleanupPlan>(
      _entryCleanSnapshots,
      plan,
      label: '清理历史备份',
    );
