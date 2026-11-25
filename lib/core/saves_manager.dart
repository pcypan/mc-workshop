/// 存档管理（纯 Dart）：扫描实例 saves 目录、zip 备份 / 还原 / 移除。
///
/// 设计要点：
/// - 只认带 level.dat 的子目录，避免把贴图包 / 临时目录当存档。
/// - 备份为 zip（相对路径无顶层包裹），还原时逐条做 zip-slip 白名单校验。
/// - 还原前把已存在的同名存档改名为 `*.before_<时间戳>`，绝不静默覆盖。
library;

import 'dart:io';

import 'package:archive/archive.dart';

/// 一个世界存档的摘要信息。
class SaveInfo {
  const SaveInfo({
    required this.dirName,
    required this.displayName,
    required this.path,
    required this.sizeBytes,
    required this.lastModified,
    required this.locked,
  });

  /// saves 下的目录名（用于拼路径）。
  final String dirName;

  /// levelname.txt 里的世界名，缺失时回退到目录名。
  final String displayName;
  final String path;
  final int sizeBytes;
  final DateTime lastModified;

  /// 存在 session.lock，说明游戏正在占用该存档。
  final bool locked;

  String get sizeLabel {
    if (sizeBytes >= 1024 * 1024 * 1024) {
      return '${(sizeBytes / 1024 / 1024 / 1024).toStringAsFixed(2)} GB';
    }
    if (sizeBytes >= 1024 * 1024) {
      return '${(sizeBytes / 1024 / 1024).toStringAsFixed(1)} MB';
    }
    return '${(sizeBytes / 1024).toStringAsFixed(0)} KB';
  }
}

String _join(String a, String b) => '$a${Platform.pathSeparator}$b';

/// zip-slip 白名单：逐段过滤，拒绝 `..`、尾随空格/点、盘符与冒号。
String? safeSaveEntry(String name) {
  final parts = <String>[];
  for (final p in name.replaceAll('\\', '/').split('/')) {
    if (p.isEmpty || p == '.') continue;
    if (p == '..') return null;
    if (p != p.trimRight()) return null;
    if (p.contains(':') || p.contains('\u0000')) return null;
    parts.add(p);
  }
  return parts.isEmpty ? null : parts.join(Platform.pathSeparator);
}

String _safeFileName(String name) {
  final cleaned = name.replaceAll(RegExp(r'[\\/:*?"<>|]'), '_').trim();
  return cleaned.isEmpty ? 'world' : cleaned;
}

String _stamp(DateTime t) {
  String two(int n) => n.toString().padLeft(2, '0');
  return '${t.year}${two(t.month)}${two(t.day)}_${two(t.hour)}${two(t.minute)}${two(t.second)}';
}

/// 扫描 `<minecraftDir>/saves` 下的世界存档，按修改时间倒序。
List<SaveInfo> listSaves(String minecraftDir) {
  final savesRoot = Directory(_join(minecraftDir, 'saves'));
  if (!savesRoot.existsSync()) return const [];
  final out = <SaveInfo>[];
  for (final e in savesRoot.listSync()) {
    if (e is! Directory) continue;
    final name = e.path.split(Platform.pathSeparator).last;
    if (name.startsWith('.')) continue;
    final levelDat = File(_join(e.path, 'level.dat'));
    if (!levelDat.existsSync()) continue;

    var displayName = name;
    final levelNameFile = File(_join(e.path, 'levelname.txt'));
    if (levelNameFile.existsSync()) {
      try {
        final text = levelNameFile.readAsStringSync().trim();
        if (text.isNotEmpty) displayName = text.split('\n').first.trim();
      } catch (_) {
        // levelname.txt 读取失败就用目录名，不影响扫描。
      }
    }

    var size = 0;
    try {
      for (final f in e.listSync(recursive: true)) {
        if (f is File) size += f.lengthSync();
      }
    } catch (_) {
      // 个别文件被占用时仍返回存档摘要。
    }

    DateTime modified;
    try {
      modified = levelDat.lastModifiedSync();
    } catch (_) {
      modified = DateTime.fromMillisecondsSinceEpoch(0);
    }

    out.add(SaveInfo(
      dirName: name,
      displayName: displayName,
      path: e.path,
      sizeBytes: size,
      lastModified: modified,
      locked: File(_join(e.path, 'session.lock')).existsSync(),
    ));
  }
  out.sort((a, b) => b.lastModified.compareTo(a.lastModified));
  return out;
}

/// 把一个存档目录压缩成 zip。返回 (输出路径, 说明)。
(String?, String) backupSave(SaveInfo save, String backupDir) {
  try {
    Directory(backupDir).createSync(recursive: true);
    final out = _join(backupDir, '${_safeFileName(save.dirName)}_${_stamp(DateTime.now())}.zip');
    final archive = Archive();
    final root = save.path;
    for (final f in Directory(root).listSync(recursive: true)) {
      if (f is! File) continue;
      // 带上世界目录名作为 zip 顶层，还原时才能识别并覆盖原存档。
      final rel = '${save.dirName}/${f.path.substring(root.length)}';
      final safe = safeSaveEntry(rel);
      if (safe == null) continue;
      final bytes = f.readAsBytesSync();
      archive.addFile(ArchiveFile(safe, bytes.length, bytes));
    }
    final encoded = ZipEncoder().encode(archive);
    if (encoded == null) return (null, '压缩失败：编码器返回空结果');
    File(out).writeAsBytesSync(encoded);
    return (out, '已备份「${save.displayName}」→ ${File(out).lengthSync()} 字节');
  } catch (e) {
    return (null, '备份失败：$e');
  }
}

class SaveRestoreResult {
  const SaveRestoreResult({
    required this.ok,
    required this.message,
    this.restoredName = '',
    this.previousKeptAs = '',
  });

  final bool ok;
  final String message;
  final String restoredName;
  final String previousKeptAs;
}

/// 从 zip 还原存档到 `<minecraftDir>/saves`。
///
/// 旧存档不会被删除：存在同名目录时改名为 `<name>.before_<时间戳>` 保留。
(String, SaveRestoreResult) restoreSave(String zipPath, String minecraftDir) {
  final savesRoot = Directory(_join(minecraftDir, 'saves'));
  final tempRoot = Directory(_join(savesRoot.path, '.mcworkshop_restore'));
  try {
    final bytes = File(zipPath).readAsBytesSync();
    final archive = ZipDecoder().decodeBytes(bytes);
    if (tempRoot.existsSync()) tempRoot.deleteSync(recursive: true);
    tempRoot.createSync(recursive: true);

    var restoredDir = '';
    for (final f in archive.files) {
      if (f.isFile) {
        final rel = safeSaveEntry(f.name);
        if (rel == null) continue;
        final out = File(_join(tempRoot.path, rel));
        out.parent.createSync(recursive: true);
        out.writeAsBytesSync(f.content as List<int>);
        final first = rel.split(Platform.pathSeparator).first;
        if (File(_join(_join(tempRoot.path, first), 'level.dat')).existsSync()) {
          restoredDir = first;
        }
      }
    }
    if (restoredDir.isEmpty) {
      // 兼容「zip 内直接就是 level.dat」的打包方式。
      if (File(_join(tempRoot.path, 'level.dat')).existsSync()) {
        restoredDir = '.';
      }
    }
    if (restoredDir.isEmpty) {
      return ('未找到 level.dat：这不是有效的存档备份', const SaveRestoreResult(ok: false, message: '无效的存档备份'));
    }

    savesRoot.createSync(recursive: true);
    final source = restoredDir == '.'
        ? tempRoot
        : Directory(_join(tempRoot.path, restoredDir));
    final targetName = restoredDir == '.'
        ? _safeFileName(zipPath.split(RegExp(r'[\\/]')).last.replaceAll(RegExp(r'\.zip$', caseSensitive: false), ''))
        : restoredDir;
    final target = Directory(_join(savesRoot.path, targetName));

    var keptAs = '';
    if (target.existsSync()) {
      final backup = Directory('${target.path}.before_${_stamp(DateTime.now())}');
      target.renameSync(backup.path);
      keptAs = backup.path.split(Platform.pathSeparator).last;
    }
    source.renameSync(target.path);
    if (tempRoot.existsSync()) {
      try {
        tempRoot.deleteSync(recursive: true);
      } catch (_) {
        // 临时目录残留不影响还原结果。
      }
    }
    return (
      '存档「$targetName」已还原${keptAs.isEmpty ? '' : '，原存档保留为 $keptAs'}',
      SaveRestoreResult(ok: true, message: '还原成功', restoredName: targetName, previousKeptAs: keptAs),
    );
  } catch (e) {
    if (tempRoot.existsSync()) {
      try {
        tempRoot.deleteSync(recursive: true);
      } catch (_) {}
    }
    return ('还原失败：$e', SaveRestoreResult(ok: false, message: '还原失败：$e'));
  }
}

/// 撤销一次 [restoreSave]：把 `.before_` 备份改名回原存档；还原前没有同名
/// 存档时则删除还原出的目录。返回 (说明, 是否成功)。
///
/// 与 [restoreSave] 对称，供界面的「撤销」SnackBar 调用。
(String, bool) undoRestore(String minecraftDir, SaveRestoreResult res) {
  if (!res.ok || res.restoredName.isEmpty) {
    return ('没有可撤销的还原', false);
  }
  try {
    final savesRoot = Directory(_join(minecraftDir, 'saves'));
    final restored =
        Directory(_join(savesRoot.path, res.restoredName));
    if (res.previousKeptAs.isNotEmpty) {
      final kept = Directory(_join(savesRoot.path, res.previousKeptAs));
      if (!kept.existsSync()) return ('备份目录不存在，无法撤销', false);
      if (restored.existsSync()) restored.deleteSync(recursive: true);
      kept.renameSync(restored.path);
      return ('已撤销还原，原存档已恢复', true);
    }
    if (restored.existsSync()) restored.deleteSync(recursive: true);
    return ('已撤销还原，还原出的存档已移除', true);
  } catch (e) {
    return ('撤销还原失败：$e', false);
  }
}

/// 移除存档：移动到 saves/.mcworkshop_trash/ 而不是硬删除，可人工找回。
(String, bool) removeSave(SaveInfo save) {
  try {
    final trash = Directory(_join(Directory(save.path).parent.path, '.mcworkshop_trash'));
    trash.createSync(recursive: true);
    final target = Directory(_join(trash.path, '${save.dirName}_${_stamp(DateTime.now())}'));
    Directory(save.path).renameSync(target.path);
    return ('已移除「${save.displayName}」（可在 saves/.mcworkshop_trash 找回）', true);
  } catch (e) {
    return ('移除失败：$e', false);
  }
}
