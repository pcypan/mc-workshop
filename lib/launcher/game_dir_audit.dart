/// 游戏目录体检：统计各子目录占用，并找出可以安全清理的垃圾。
///
/// 为什么单独一个模块：`assets` / `libraries` 动辄几万个文件，递归求和
/// 必须在 isolate 里跑；而「哪些能删」是纯规则，单测友好。
library;

import 'dart:io';
import 'dart:isolate';

/// 一个子目录的占用。
class DirUsage {
  final String label;
  final String path;
  final int bytes;
  final int files;
  const DirUsage({
    required this.label,
    required this.path,
    required this.bytes,
    required this.files,
  });

  bool get exists => files > 0 || bytes > 0;
}

/// 体检结果。按体积降序，方便直接渲染。
class GameDirAudit {
  final String root;
  final List<DirUsage> usages;
  final int totalBytes;
  final int totalFiles;
  const GameDirAudit({
    required this.root,
    required this.usages,
    required this.totalBytes,
    required this.totalFiles,
  });
}

/// 可清理项。
class CleanupItem {
  final String label;
  final String path;
  final int bytes;
  final int files;
  final bool isDirectory;

  /// 删除前给用户看的一句话，说明为什么可以删。
  final String reason;
  const CleanupItem({
    required this.label,
    required this.path,
    required this.bytes,
    required this.files,
    required this.isDirectory,
    required this.reason,
  });
}

/// 体检关注的标准子目录（顺序 = 展示顺序）。
const List<(String, String)> kAuditDirs = [
  ('versions', '游戏版本'),
  // 1.7.3～1.7.6 的旧整合包位置；1.7.7 起装进 versions，但仍保留这一项
  // 以便体检/清理升级后残留的旧目录。
  ('installed', '整合包（旧位置）'),
  ('mods', '共享模组'),
  ('libraries', '依赖库'),
  ('assets', '资源文件'),
  ('downloads', '下载缓存'),
  ('logs', '日志'),
  ('crash-reports', '崩溃报告'),
];

/// 同步实现，供 isolate 与单测调用。
GameDirAudit auditGameDir(String root) {
  final sep = Platform.pathSeparator;
  final usages = <DirUsage>[];
  var total = 0;
  var totalFiles = 0;
  for (final (name, label) in kAuditDirs) {
    final dir = Directory('$root$sep$name');
    final (bytes, files) = dir.existsSync() ? _measure(dir.path) : (0, 0);
    total += bytes;
    totalFiles += files;
    usages.add(
      DirUsage(label: label, path: dir.path, bytes: bytes, files: files),
    );
  }
  usages.sort((a, b) => b.bytes.compareTo(a.bytes));
  return GameDirAudit(
    root: root,
    usages: usages,
    totalBytes: total,
    totalFiles: totalFiles,
  );
}

/// 在后台 isolate 里体检（大目录递归很占 CPU）。
Future<GameDirAudit> auditGameDirInIsolate(String root) =>
    Isolate.run(() => auditGameDir(root));

(int, int) _measure(String path) {
  var bytes = 0;
  var files = 0;
  try {
    for (final e in Directory(
      path,
    ).listSync(recursive: true, followLinks: false)) {
      if (e is! File) continue;
      try {
        bytes += e.lengthSync();
        files++;
      } catch (_) {}
    }
  } catch (_) {}
  return (bytes, files);
}

/// 找出可清理的垃圾。只碰「可再生成 / 纯排障」内容，绝不碰存档与模组：
/// - `versions/<实例>/natives*`：启动时按需重新解压；
/// - `logs/*.log.gz`：MC/启动器滚动压缩的历史日志（latest.log 保留）；
/// - `crash-reports/*.txt`：历史崩溃报告（最新的也保留一份给排查）。
/// [now] 仅测试用：把「3 天未改动」的判定基准前移/后移，便于构造过期目录。
List<CleanupItem> findCleanupTargets(String root, {DateTime? now}) {
  final sep = Platform.pathSeparator;
  final out = <CleanupItem>[];

  // ① 过期 natives：只收 3 天内没动过的，避免删掉正在运行的会话。
  final versions = Directory('$root${sep}versions');
  if (versions.existsSync()) {
    final cutoff = (now ?? DateTime.now()).subtract(const Duration(days: 3));
    for (final v in versions.listSync(followLinks: false)) {
      if (v is! Directory) continue;
      for (final n in v.listSync(followLinks: false)) {
        if (n is! Directory) continue;
        final name = n.path.split(sep).last.toLowerCase();
        if (name != 'natives' && !name.startsWith('natives_')) continue;
        try {
          if (n.statSync().modified.isAfter(cutoff)) continue;
        } catch (_) {
          continue;
        }
        final (bytes, files) = _measure(n.path);
        if (files == 0) continue;
        out.add(
          CleanupItem(
            label: '${v.path.split(sep).last} / ${n.path.split(sep).last}',
            path: n.path,
            bytes: bytes,
            files: files,
            isDirectory: true,
            reason: '启动时会按需重新解压',
          ),
        );
      }
    }
  }

  // ② 滚动归档日志（latest.log 不动）。
  final logs = Directory('$root${sep}logs');
  if (logs.existsSync()) {
    for (final f in logs.listSync(followLinks: false)) {
      if (f is! File) continue;
      if (!f.path.toLowerCase().endsWith('.log.gz')) continue;
      try {
        out.add(
          CleanupItem(
            label: 'logs/${f.path.split(sep).last}',
            path: f.path,
            bytes: f.lengthSync(),
            files: 1,
            isDirectory: false,
            reason: '历史日志归档，排查时一般只看 latest.log',
          ),
        );
      } catch (_) {}
    }
  }

  // ③ 历史崩溃报告：保留最新一份，其余可删。
  final crashes = Directory('$root${sep}crash-reports');
  if (crashes.existsSync()) {
    final reports = <File>[];
    for (final f in crashes.listSync(followLinks: false)) {
      if (f is File && f.path.toLowerCase().endsWith('.txt')) reports.add(f);
    }
    reports.sort((a, b) {
      try {
        return b.lastModifiedSync().compareTo(a.lastModifiedSync());
      } catch (_) {
        return 0;
      }
    });
    for (var i = 1; i < reports.length; i++) {
      try {
        out.add(
          CleanupItem(
            label: 'crash-reports/${reports[i].path.split(sep).last}',
            path: reports[i].path,
            bytes: reports[i].lengthSync(),
            files: 1,
            isDirectory: false,
            reason: '历史崩溃报告（保留最新一份）',
          ),
        );
      } catch (_) {}
    }
  }
  return out;
}

/// 执行清理。返回真正释放的字节数（删失败的不计入）。
int cleanItems(List<CleanupItem> items) {
  var freed = 0;
  for (final it in items) {
    try {
      if (it.isDirectory) {
        final d = Directory(it.path);
        if (d.existsSync()) {
          d.deleteSync(recursive: true);
          freed += it.bytes;
        }
      } else {
        final f = File(it.path);
        if (f.existsSync()) {
          f.deleteSync();
          freed += it.bytes;
        }
      }
    } catch (_) {
      // 被占用就跳过，下次再清。
    }
  }
  return freed;
}

/// 人类可读的体积。
String formatBytes(int bytes) {
  if (bytes < 1024) return '$bytes B';
  final kb = bytes / 1024;
  if (kb < 1024) return '${kb.toStringAsFixed(0)} KB';
  final mb = kb / 1024;
  if (mb < 1024) return '${mb.toStringAsFixed(1)} MB';
  return '${(mb / 1024).toStringAsFixed(2)} GB';
}
