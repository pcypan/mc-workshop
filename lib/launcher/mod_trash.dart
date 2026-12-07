/// 模组回收站（mods/.trash/）数据层：列出 / 还原 / 彻底删除 / 清空。
///
/// 与 mod_manager.dart 的 [trashMod] 对应——删除只是移动到这里，不真删。
/// 纯 Dart（无 Flutter 依赖），可在 package:test 下直接单测。
///
/// 命名约定（与 [trashMod] 一致）：
/// - 普通删除：`.trash/<原名>.jar`，同名冲突时 `.jar.2`、`.jar.3`…
/// - 还原时若 mods 目录已有同名文件，自动加 `.restored` 后缀避免覆盖；
///   原名为 `.jar.disabled` 的记录还原后保持禁用态。
library;

import 'dart:io';

import '../core/safe_fs.dart';

/// 回收站里的一条模组记录。
class TrashEntry {
  /// 回收站内的绝对路径。
  final String path;

  /// 显示名（去掉去重后缀里的 `.2`、`.3`）。
  final String displayName;

  /// 还原目标路径（mods/<原名>.jar）。
  final String restorePath;

  /// 还原后是否保持禁用态（原名带 .jar.disabled）。
  final bool keepDisabled;

  /// 文件大小（字节）。
  final int sizeBytes;

  const TrashEntry({
    required this.path,
    required this.displayName,
    required this.restorePath,
    required this.keepDisabled,
    required this.sizeBytes,
  });
}

/// 回收站目录名。
const String kTrashDirName = '.trash';

String trashDir(String modsDir) =>
    '$modsDir${Platform.pathSeparator}$kTrashDirName';

/// 列出回收站内的 jar 文件，按修改时间倒序（最近删除的在前）。
List<TrashEntry> listTrash(String modsDir) {
  final dir = Directory(trashDir(modsDir));
  if (!dir.existsSync()) return const [];
  final entries = <TrashEntry>[];
  // 识别 `.jar` 与 `.jar.disabled`（含 trashMod 冲突生成的去重后缀 `.2`/`.3`）。
  final jarRe = RegExp(r'\.jar(\.disabled)?(\.\d+)?$');
  for (final f in dir.listSync().whereType<File>()) {
    final name = f.uri.pathSegments.last;
    final lower = name.toLowerCase();
    if (jarRe.firstMatch(lower) == null) continue;
    // 还原目标：去掉去重后缀 `.2`/`.3`；`.jar.disabled` 记录保留禁用后缀。
    final jarIdx = lower.indexOf('.jar');
    final stem = name.substring(0, jarIdx);
    final isDisabled = lower.contains('.jar.disabled');
    final base = isDisabled ? '$stem.jar.disabled' : '$stem.jar';
    final sep = Platform.pathSeparator;
    entries.add(
      TrashEntry(
        path: f.path,
        displayName: base,
        restorePath: '$modsDir$sep$base',
        keepDisabled: isDisabled,
        sizeBytes: f.lengthSync(),
      ),
    );
  }
  entries.sort((a, b) {
    final t = File(a.path)
        .lastModifiedSync()
        .compareTo(File(b.path).lastModifiedSync());
    return -t; // 最近删除在前
  });
  return entries;
}

/// 还原一条记录到 mods 目录。返回还原后的路径。
///
/// - 原名为 `.jar.disabled` 的记录还原后保持禁用态（文件名不变）。
/// - mods 目录已存在同名时自动改 `.restored.jar`（或 `.restored.2.jar`），
///   不覆盖现有文件。
String restoreTrash(String modsDir, TrashEntry entry) {
  final sep = Platform.pathSeparator;
  final base = entry.restorePath.split(sep).last;
  final isDisabled = base.toLowerCase().endsWith('.disabled');
  var dstName = base;
  var dst = '$modsDir$sep$dstName';
  var n = 1;
  while (File(dst).existsSync()) {
    final dot = dstName.indexOf('.jar');
    final stem = dot >= 0 ? dstName.substring(0, dot) : dstName;
    dstName =
        '$stem.restored${n > 1 ? '.$n' : ''}.jar'
        '${isDisabled ? '.disabled' : ''}';
    dst = '$modsDir$sep$dstName';
    n++;
  }
  if (!File(entry.path).existsSync()) {
    throw Exception('回收站里的文件已不存在：${entry.path}');
  }
  File(entry.path).renameSync(dst);
  return dst;
}

/// 彻底删除一条回收站记录（不可恢复）。返回是否真的从磁盘消失。
///
/// 不能只调 `deleteSync()`：某些环境（安全软件的文档保护）会返回成功但
/// 文件仍在，回收站会显示「已清空」却占用着几百 MB。删完必须复查。
bool deleteTrashEntry(TrashEntry entry) {
  final f = File(entry.path);
  if (!f.existsSync()) return true;
  return deleteFileVerified(entry.path) != DeleteOutcome.blocked;
}

/// 清空回收站。返回删除数量；有失败时抛异常。
int clearTrash(String modsDir) {
  final entries = listTrash(modsDir);
  var removed = 0;
  final errors = <String>[];
  for (final e in entries) {
    try {
      if (deleteTrashEntry(e)) {
        removed++;
      } else {
        errors.add('${e.displayName}: 删除被系统拦截（文件仍在磁盘）');
      }
    } catch (err) {
      errors.add('${e.displayName}: $err');
    }
  }
  if (errors.isNotEmpty) {
    throw Exception('部分文件删除失败：${errors.join('；')}');
  }
  return removed;
}
