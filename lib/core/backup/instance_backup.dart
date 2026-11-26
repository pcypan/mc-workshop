/// 实例配置 / 模组一键备份与还原。
///
/// 与 saves_manager 的「单存档备份」互补：这里把整个 config/ 或 mods/
/// 目录压成 zip，还原时先把现有目录改名为 `.before_<时间戳>` 保留，
/// 再解压，绝不静默覆盖。zip-slip 校验复用 saves_manager.safeSaveEntry。
library;

import 'dart:io';

import 'package:archive/archive.dart';

import 'saves_manager.dart' show safeSaveEntry;

enum BackupPart { config, mods }

extension BackupPartX on BackupPart {
  String get dirName => switch (this) {
        BackupPart.config => 'config',
        BackupPart.mods => 'mods',
      };
  String get label => switch (this) {
        BackupPart.config => '配置',
        BackupPart.mods => '模组',
      };
}

String _join(String a, String b) => '$a${Platform.pathSeparator}$b';

String _stamp(DateTime t) {
  String two(int n) => n.toString().padLeft(2, '0');
  return '${t.year}${two(t.month)}${two(t.day)}_${two(t.hour)}${two(t.minute)}${two(t.second)}';
}

class InstanceBackupResult {
  const InstanceBackupResult({
    required this.ok,
    required this.message,
    this.path = '',
    this.fileCount = 0,
  });

  final bool ok;
  final String message;
  final String path;
  final int fileCount;
}

/// 把实例的 config/ 或 mods/ 目录压成 zip。
InstanceBackupResult backupInstancePart(
  String instanceDir,
  BackupPart part,
  String backupDir,
) {
  final source = Directory(_join(instanceDir, part.dirName));
  if (!source.existsSync()) {
    return InstanceBackupResult(ok: false, message: '${part.label}目录不存在：${source.path}');
  }
  try {
    Directory(backupDir).createSync(recursive: true);
    final safeInstance = instanceDir.replaceAll(RegExp(r'[\\/:*?"<>|]'), '_');
    final out = _join(
      backupDir,
      '${safeInstance}_${part.dirName}_${_stamp(DateTime.now())}.zip',
    );
    final archive = Archive();
    var count = 0;
    for (final f in source.listSync(recursive: true)) {
      if (f is! File) continue;
      final rel = '${part.dirName}/${f.path.substring(source.path.length)}';
      final safe = safeSaveEntry(rel);
      if (safe == null) continue;
      final bytes = f.readAsBytesSync();
      archive.addFile(ArchiveFile(safe, bytes.length, bytes));
      count++;
    }
    final encoded = ZipEncoder().encode(archive);
    if (encoded == null) {
      return const InstanceBackupResult(ok: false, message: '压缩失败：编码器返回空');
    }
    File(out).writeAsBytesSync(encoded);
    return InstanceBackupResult(
      ok: true,
      message: '已备份${part.label}：$count 个文件 → ${File(out).lengthSync()} 字节',
      path: out,
      fileCount: count,
    );
  } catch (e) {
    return InstanceBackupResult(ok: false, message: '备份失败：$e');
  }
}

InstanceBackupResult restoreInstancePart(
  String zipPath,
  String instanceDir,
  BackupPart part,
) {
  try {
    final bytes = File(zipPath).readAsBytesSync();
    final archive = ZipDecoder().decodeBytes(bytes);
    final target = Directory(_join(instanceDir, part.dirName));
    final temp = Directory(_join(instanceDir, '.mcworkshop_restore_${part.dirName}'));
    if (temp.existsSync()) temp.deleteSync(recursive: true);
    temp.createSync(recursive: true);

    var fileCount = 0;
    for (final f in archive.files) {
      if (!f.isFile) continue;
      final rel = safeSaveEntry(f.name);
      if (rel == null) continue;
      final first = rel.split(Platform.pathSeparator).first;
      // 只接受 zip 顶层是 config/ 或 mods/ 的备份，防止误还原其它包。
      if (first != part.dirName) continue;
      final out = File(_join(temp.path, rel));
      out.parent.createSync(recursive: true);
      out.writeAsBytesSync(f.content as List<int>);
      fileCount++;
    }
    if (fileCount == 0) {
      temp.deleteSync(recursive: true);
      return InstanceBackupResult(
          ok: false, message: 'zip 内没有有效的 ${part.dirName}/ 文件');
    }

    var keptAs = '';
    if (target.existsSync()) {
      final bak = Directory('${target.path}.before_${_stamp(DateTime.now())}');
      target.renameSync(bak.path);
      keptAs = bak.path;
    }
    Directory(_join(temp.path, part.dirName)).renameSync(target.path);
    if (temp.existsSync()) {
      try {
        temp.deleteSync(recursive: true);
      } catch (_) {}
    }
    return InstanceBackupResult(
      ok: true,
      message: '已还原${part.label}：$fileCount 个文件'
          '${keptAs.isEmpty ? '' : '，原${part.label}保留为 ${keptAs.split(Platform.pathSeparator).last}'}',
      fileCount: fileCount,
    );
  } catch (e) {
    return InstanceBackupResult(ok: false, message: '还原失败：$e');
  }
}
