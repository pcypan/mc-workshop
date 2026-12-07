/// 删除操作的「后置校验」工具。
///
/// 背景：部分环境会**静默吞掉**删除请求——`File.deleteSync()` 不抛异常、
/// 返回 void，文件却仍然存在。已实测的触发源：
/// - 安全软件的文档保护 / 防误删（腾讯电脑管家等）：`Remove-Item`、`del /f`
///   与 .NET `File.Delete` 全部返回成功，文件原地不动；
/// - 云同步客户端把删除后的文件重新拉回；
/// - 某些过滤驱动对 IRP_MJ_SET_INFORMATION 直接返回 STATUS_SUCCESS。
///
/// 后果是 UI 显示「已清理 3 GB」，磁盘一个字节没释放，用户会认定清理功能是坏的。
/// 所以凡是「删给用户看」的路径都走这里：删完必须复查，删不掉要能说出是哪个。
library;

import 'dart:io';

/// 单个条目的删除结果。
enum DeleteOutcome {
  /// 已经不存在（本次删掉，或本来就没有）。
  deleted,

  /// 内核删除被吞，但改名成功——原路径已干净，内容留在同目录的
  /// `.deleted-<时间戳>-<原名>` 里，需要用户稍后手动清（或重启后再删）。
  renamedAside,

  /// 既删不掉也改不了名，原路径仍然存在。
  blocked,
}

String _baseName(String path) =>
    path.split(Platform.pathSeparator).last;

String _asidePath(String path) {
  final parent = File(path).parent.path;
  return '$parent${Platform.pathSeparator}'
      '.deleted-${DateTime.now().millisecondsSinceEpoch}-${_baseName(path)}';
}

/// 删除单个文件并校验结果。
DeleteOutcome deleteFileVerified(String path) {
  final f = File(path);
  if (!f.existsSync()) return DeleteOutcome.deleted;
  try {
    f.deleteSync();
  } catch (_) {}
  if (!f.existsSync()) return DeleteOutcome.deleted;

  // 删除被吞：改名通常还能成功（实测同一环境下 rename 正常）。
  // 原路径干净即视为「对用户而言已删除」，残留物用 .deleted- 前缀标识。
  try {
    f.renameSync(_asidePath(path));
    if (!f.existsSync()) return DeleteOutcome.renamedAside;
  } catch (_) {}
  return DeleteOutcome.blocked;
}

/// 删除整棵目录并校验结果。
DeleteOutcome deleteTreeVerified(String path) {
  final d = Directory(path);
  if (!d.existsSync()) return DeleteOutcome.deleted;
  try {
    d.deleteSync(recursive: true);
  } catch (_) {}
  if (!d.existsSync()) return DeleteOutcome.deleted;

  try {
    d.renameSync(_asidePath(path));
    if (!d.existsSync()) return DeleteOutcome.renamedAside;
  } catch (_) {}
  return DeleteOutcome.blocked;
}

/// 一批删除的汇总，用于给用户一句可读的结论。
class DeleteReport {
  int deleted = 0;
  int renamedAside = 0;
  final List<String> blockedPaths = <String>[];

  bool get allOk => blockedPaths.isEmpty;
  int get total => deleted + renamedAside + blockedPaths.length;
  int get failed => blockedPaths.length;

  void add(String path, DeleteOutcome outcome) {
    switch (outcome) {
      case DeleteOutcome.deleted:
        deleted++;
      case DeleteOutcome.renamedAside:
        renamedAside++;
      case DeleteOutcome.blocked:
        blockedPaths.add(path);
    }
  }

  /// 一句中文结论；全部正常时返回 null，调用方按需决定是否提示。
  String? describe({String action = '删除'}) {
    if (allOk && renamedAside == 0) return null;
    if (allOk) {
      return '$action完成：$deleted 项已清除，$renamedAside 项被系统拦下删除、'
          '已改名隔离（.deleted- 前缀），重启后可手动清理';
    }
    final sample = blockedPaths.take(3).map(_baseName).join('、');
    final more = blockedPaths.length > 3 ? ' 等 ${blockedPaths.length} 项' : '';
    return '$action部分失败：$failed 项无法删除（$sample$more）。'
        '通常是安全软件的文档保护在拦截，请关闭后重试';
  }

  /// 明细用：给日志/诊断面板逐条列出失败路径。
  List<String> get blocked => List<String>.unmodifiable(blockedPaths);
}

/// 批量删除文件。
DeleteReport deleteFilesVerified(Iterable<String> paths) {
  final report = DeleteReport();
  for (final p in paths) {
    report.add(p, deleteFileVerified(p));
  }
  return report;
}

/// 批量删除目录。
DeleteReport deleteTreesVerified(Iterable<String> paths) {
  final report = DeleteReport();
  for (final p in paths) {
    report.add(p, deleteTreeVerified(p));
  }
  return report;
}
