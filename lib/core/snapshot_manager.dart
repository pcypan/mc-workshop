/// 快照/备份文件的集中式保留策略。
///
/// userdata 目录里会积累三类可自动回收的备份文件：
///  - 滚动快照 glossary.snap.<时间戳>.json（每次编辑词库生成）
///  - 一次性修复备份 glossary.json.before_*.json 等（历史修复脚本留下）
///  - 配置备份 config.before_*.json
/// 固定备份 glossary.backup.json 是「还原备份」入口依赖，永不自动删除。
///
/// 纯 Dart（仅 dart:io），扫描/分组/排期与删除分离，便于单测与预览。
library;

import 'dart:io';

/// 一类备份文件的保留策略。
class SnapshotRule {
  const SnapshotRule({
    required this.id,
    required this.label,
    required this.pattern,
    required this.keep,
  });

  final String id;
  final String label;

  /// 正则源字符串（RegExp 无法 const 构造，使用时再实例化）。
  final String pattern;

  /// 该类保留最近多少份，0 表示不自动清理。
  final int keep;
}

/// 默认策略：滚动快照 10 份、修复备份 5 份、配置备份 3 份。
const List<SnapshotRule> kSnapshotRules = [
  SnapshotRule(
    id: 'rolling',
    label: '词库滚动快照',
    pattern: r'^glossary\.snap\..*\.json$',
    keep: 10,
  ),
  SnapshotRule(
    id: 'fix',
    // 单条 `^glossary.*\.before_` 已覆盖 glossary.backup.json.before_*，
    // 无需再写第二条（原写法冗余且易让人误以为有两类）。
    label: '词库修复备份',
    pattern: r'^glossary.*\.before_.*$',
    keep: 5,
  ),
  SnapshotRule(
    id: 'config',
    label: '配置备份',
    pattern: r'^config\.before_.*$',
    keep: 3,
  ),
];

/// 固定备份：不参与自动清理。
bool isPinnedBackup(String name) => name == 'glossary.backup.json';

class SnapshotFile {
  const SnapshotFile(this.path, this.name, this.size, this.modified);

  final String path;
  final String name;
  final int size;
  final DateTime modified;
}

/// 一个清理计划：要删除的文件、可释放字节、各组保留数量。
class SnapshotCleanupPlan {
  const SnapshotCleanupPlan({
    this.toDelete = const [],
    this.freedBytes = 0,
    this.keptByRule = const {},
  });

  final List<SnapshotFile> toDelete;
  final int freedBytes;

  /// ruleId -> 保留份数
  final Map<String, int> keptByRule;

  bool get isEmpty => toDelete.isEmpty;
}

/// 从文件名里解析 YYYYMMDD_HHMMSS 或 ISO 风格时间戳，解析不到返回 null。
DateTime? _parseStamp(String name) {
  final m1 = RegExp(r'(\d{4})(\d{2})(\d{2})_(\d{2})(\d{2})(\d{2})').firstMatch(name);
  if (m1 != null) {
    return DateTime.tryParse(
      '${m1.group(1)}-${m1.group(2)}-${m1.group(3)}T'
      '${m1.group(4)}:${m1.group(5)}:${m1.group(6)}',
    );
  }
  // 滚动快照名形如 glossary.snap.2026-11-15T22-16-48.json，时间部分用 '-' 分隔，
  // DateTime 无法直接解析，需把日期之后的 '-' 换回 ':'。
  final m2 = RegExp(r'(\d{4}-\d{2}-\d{2})T(\d{2})-(\d{2})-(\d{2})')
      .firstMatch(name);
  if (m2 != null) {
    return DateTime.tryParse(
      '${m2.group(1)}T${m2.group(2)}:${m2.group(3)}:${m2.group(4)}',
    );
  }
  return null;
}

DateTime _sortTime(SnapshotFile f) => _parseStamp(f.name) ?? f.modified;

/// 扫描 dataDir 下的备份文件，按 [rules] 生成清理计划，不执行删除。
///
/// [entries] 可注入以脱离真实文件系统做测试；[now] 保留参数以便未来做
/// 「保留最近 N 天」策略（当前未使用，先占位）。
SnapshotCleanupPlan planSnapshotCleanup(
  String dataDir, {
  List<SnapshotRule> rules = kSnapshotRules,
  List<FileSystemEntity>? entries,
  DateTime? now,
}) {
  final dir = Directory(dataDir);
  final files = (entries ?? (dir.existsSync() ? dir.listSync() : const <FileSystemEntity>[]))
      .whereType<File>()
      .map((f) {
    try {
      return SnapshotFile(
        f.path,
        f.uri.pathSegments.isNotEmpty ? f.uri.pathSegments.last : f.path,
        f.lengthSync(),
        f.lastModifiedSync(),
      );
    } catch (_) {
      return null;
    }
  }).whereType<SnapshotFile>().toList();

  final toDelete = <SnapshotFile>[];
  final scheduledPaths = <String>{};
  final kept = <String, int>{};

  for (final rule in rules) {
    final re = RegExp(rule.pattern);
    final group = files
        .where((f) => re.hasMatch(f.name))
        .toList()
      ..sort((a, b) => _sortTime(b).compareTo(_sortTime(a)));
    kept[rule.id] = group.length;
    if (rule.keep <= 0 || group.length <= rule.keep) continue;
    // 若将来规则出现交集，同一文件只排期删除一次，避免重复计数/重复删。
    for (final f in group.skip(rule.keep)) {
      if (scheduledPaths.add(f.path)) toDelete.add(f);
    }
    kept[rule.id] = rule.keep;
  }

  var freed = 0;
  for (final f in toDelete) {
    freed += f.size;
  }
  return SnapshotCleanupPlan(
    toDelete: toDelete,
    freedBytes: freed,
    keptByRule: kept,
  );
}

/// 执行清理计划，返回实际删除的文件数（文件可能已被外部删除，跳过即可）。
int applySnapshotCleanup(SnapshotCleanupPlan plan) {
  var n = 0;
  for (final f in plan.toDelete) {
    try {
      final file = File(f.path);
      if (file.existsSync()) {
        file.deleteSync();
        n++;
      }
    } catch (_) {}
  }
  return n;
}

/// 人类可读的大小描述。
String formatSnapshotBytes(int bytes) {
  if (bytes < 1024) return '$bytes B';
  if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
  return '${(bytes / 1048576).toStringAsFixed(1)} MB';
}
