/// 翻译诊断存储层：失败队列、结构化日志、任务进度快照。
///
/// 设计约束：
/// - 纯 Dart，零 Flutter 依赖，便于 package:test 直接覆盖。
/// - 全部写入 userdata，由 AppConfig.dataDir 决定根目录；不在本文件里
///   重复探测 userdata（避免与 crash_logger / diagnostic_bundle 分叉）。
/// - 任何磁盘异常都静默降级：诊断能力绝不能让翻译主流程崩掉。
/// - JSON 落盘统一走 .tmp + rename，避免半截文件。
library;

import 'dart:convert';
import 'dart:io';

/// 一条失败翻译条目。
///
/// [key] 是语言文件里的原始键；[source] 是原文。重试时按 [source] 去重，
/// 因为同一个英文短句会出现在几十个 mod 里，key 却各不相同。
enum TranslateFailureKind {
  batch,
  missingKey,
  placeholder,
  engine,
  parse,
  pack,
  general,
}

/// 失败回调：key / 原文 / 原因 / 类型。
typedef TranslateFailureCallback =
    void Function(String key, String source, String reason, String kind);

/// 回调里的 kind 是字符串，转成枚举；未知值降级为 general。
TranslateFailureKind failureKindFromName(String name) =>
    TranslateFailureKind.values.firstWhere(
      (e) => e.name == name,
      orElse: () => TranslateFailureKind.general,
    );

class FailureEntry {
  final String key;
  final String source;
  String reason;
  final TranslateFailureKind kind;
  final String? jarPath;
  final DateTime time;
  int retryCount;
  bool resolved;

  FailureEntry({
    required this.key,
    required this.source,
    required this.reason,
    required this.kind,
    this.jarPath,
    DateTime? time,
    this.retryCount = 1,
    this.resolved = false,
  }) : time = time ?? DateTime.now();

  /// 列表里优先显示文件名 + key，方便定位是哪个 mod 的哪一条。
  String get displayKey {
    final name = jarPath?.split(RegExp(r'[\\/]')).last;
    return (name == null || name.isEmpty) ? key : '$name · $key';
  }

  Map<String, dynamic> toJson() => {
        'key': key,
        'source': source,
        'reason': reason,
        'kind': kind.name,
        'jarPath': ?jarPath,
        'time': time.toIso8601String(),
        'retryCount': retryCount,
        'resolved': resolved,
      };

  factory FailureEntry.fromJson(Map<String, dynamic> json) => FailureEntry(
        key: '${json['key'] ?? ''}',
        source: '${json['source'] ?? ''}',
        reason: '${json['reason'] ?? ''}',
        kind: TranslateFailureKind.values.firstWhere(
          (e) => e.name == json['kind'],
          orElse: () => TranslateFailureKind.general,
        ),
        jarPath: json['jarPath'] == null ? null : '${json['jarPath']}',
        time: DateTime.tryParse('${json['time'] ?? ''}') ?? DateTime.now(),
        retryCount: json['retryCount'] is int ? json['retryCount'] as int : 1,
        resolved: json['resolved'] == true,
      );

  @override
  String toString() => '$displayKey：${reason.isEmpty ? '失败' : reason}';
}

/// 持久化失败队列：userdata/failed_translations.json。
class FailureQueue {
  final String path;
  final List<FailureEntry> _items = [];

  FailureQueue(this.path) {
    _load();
  }

  void _load() {
    try {
      final f = File(path);
      if (!f.existsSync()) return;
      final data = jsonDecode(f.readAsStringSync());
      if (data is! List) return;
      for (final raw in data) {
        if (raw is Map) _items.add(FailureEntry.fromJson(Map<String, dynamic>.from(raw)));
      }
    } catch (_) {}
  }

  List<FailureEntry> get all => List.unmodifiable(_items);
  List<FailureEntry> get unresolved =>
      List.unmodifiable(_items.where((e) => !e.resolved).toList());
  int get unresolvedCount => _items.where((e) => !e.resolved).length;

  String _dedupeKey(FailureEntry e) =>
      '${e.key}\u001f${e.source}\u001f${e.reason}\u001f${e.jarPath ?? ''}';

  /// 追加一条失败。同键同因的未解决条目只保留一条，只更新次数与时间。
  void enqueue(FailureEntry entry) {
    final marker = _dedupeKey(entry);
    for (final old in _items) {
      if (!old.resolved && _dedupeKey(old) == marker) {
        old.retryCount++;
        old.reason = entry.reason;
        save();
        return;
      }
    }
    _items.insert(0, entry);
    // 防止长期运行后无限增长：只保留最近 500 条。
    if (_items.length > 500) _items.removeRange(500, _items.length);
    save();
  }

  void enqueueSimple({
    required String key,
    required String source,
    required String reason,
    TranslateFailureKind kind = TranslateFailureKind.general,
    String? jarPath,
  }) {
    enqueue(
      FailureEntry(
        key: key,
        source: source,
        reason: reason,
        kind: kind,
        jarPath: jarPath,
      ),
    );
  }

  /// 把匹配项标为已解决，返回实际改动条数。
  int resolveWhere(bool Function(FailureEntry entry) predicate) {
    var changed = 0;
    for (final e in _items) {
      if (!e.resolved && predicate(e)) {
        e.resolved = true;
        changed++;
      }
    }
    if (changed > 0) save();
    return changed;
  }

  void clear() {
    _items.clear();
    save();
  }

  String toText() => unresolved.map((e) => e.toString()).join('\n');

  void save() => _writeJsonAtomically(
        path,
        _items.map((e) => e.toJson()).toList(),
      );
}

/// 结构化翻译日志：userdata/translate_log.jsonl，每行一条 JSON。
class TranslationLogSink {
  final String path;
  static const int maxLines = 2000;

  /// 超过 [maxLines] 后不立刻压缩，攒到 1.25 倍再截一次。
  ///
  /// 旧实现每写一行都要 `readAsLinesSync()` 数行数、超限再读一遍并整篇重写，
  /// 等于每条日志都做一次 O(文件) 的同步读盘。汉化时一秒能出十几条日志，
  /// 于是主 isolate 常年泡在同步 IO 里，界面自然一顿一顿——而任务管理器里
  /// 物理内存还剩一大半，用户看到的却是「内存够却卡」。
  static int get _compactThreshold => maxLines + maxLines ~/ 4;

  TranslationLogSink(this.path);

  /// 当前行数缓存。首次 append 时从磁盘数一次，之后靠自增维护，
  /// 不再每写一行就把整份日志读回来。
  int? _lineCount;
  bool _parentReady = false;

  void append(String level, String message, {String? taskId}) {
    try {
      final f = File(path);
      if (!_parentReady) {
        f.parent.createSync(recursive: true);
        _parentReady = true;
      }
      final line = jsonEncode({
        'time': DateTime.now().toIso8601String(),
        'level': level,
        'message': message,
        'taskId': ?taskId,
      });
      f.writeAsStringSync('$line\n', mode: FileMode.append);
      var count = (_lineCount ??= _countLines(f)) + 1;
      if (count > _compactThreshold) {
        final kept = f.readAsLinesSync().skip(count - maxLines).toList();
        f.writeAsStringSync('${kept.join('\n')}\n');
        count = kept.length;
      }
      _lineCount = count;
    } catch (_) {}
  }

  /// 数一次现有行数，失败按 0 处理（下一条日志会把它补正回来）。
  static int _countLines(File f) {
    try {
      if (!f.existsSync()) return 0;
      var n = 0;
      for (final _ in f.readAsLinesSync()) {
        n++;
      }
      return n;
    } catch (_) {
      return 0;
    }
  }

  /// 最近若干行，格式化为日志页可直接显示的文本（旧在前）。
  List<String> recent({int limit = 300}) {
    try {
      final f = File(path);
      if (!f.existsSync()) return const [];
      final lines = f.readAsLinesSync();
      final take = lines.length > limit ? lines.skip(lines.length - limit) : lines;
      return take.map((line) {
        try {
          final data = jsonDecode(line) as Map<String, dynamic>;
          final t = DateTime.tryParse('${data['time'] ?? ''}');
          final stamp = t == null
              ? ''
              : '[${t.hour.toString().padLeft(2, '0')}:'
                  '${t.minute.toString().padLeft(2, '0')}:'
                  '${t.second.toString().padLeft(2, '0')}] ';
          final level = '${data['level'] ?? 'info'}'.toUpperCase();
          return '$stamp$level ${data['message'] ?? ''}';
        } catch (_) {
          return line;
        }
      }).toList();
    } catch (_) {
      return const [];
    }
  }

  void clear() {
    try {
      if (File(path).existsSync()) File(path).writeAsStringSync('');
    } catch (_) {}
  }
}

/// 一条任务进度快照。
class ProgressSnapshot {
  final String id;
  final String label;
  final double? progress;
  final String status;
  final DateTime startedAt;
  final DateTime updatedAt;
  final String? phase;

  const ProgressSnapshot({
    required this.id,
    required this.label,
    required this.progress,
    required this.status,
    required this.startedAt,
    required this.updatedAt,
    this.phase,
  });

  Map<String, dynamic> toJson() => {
        'id': id,
        'label': label,
        'progress': progress,
        'status': status,
        'startedAt': startedAt.toIso8601String(),
        'updatedAt': updatedAt.toIso8601String(),
        'phase': ?phase,
      };

  factory ProgressSnapshot.fromJson(Map<String, dynamic> json) =>
      ProgressSnapshot(
        id: '${json['id'] ?? ''}',
        label: '${json['label'] ?? ''}',
        progress: json['progress'] is num ? (json['progress'] as num).toDouble() : null,
        status: '${json['status'] ?? 'running'}',
        startedAt:
            DateTime.tryParse('${json['startedAt'] ?? ''}') ?? DateTime.now(),
        updatedAt:
            DateTime.tryParse('${json['updatedAt'] ?? ''}') ?? DateTime.now(),
        phase: json['phase'] == null ? null : '${json['phase']}',
      );
}

/// 任务进度快照：userdata/task_progress.json。
/// 最多保留 12 条，与 TaskRegistry.maxHistory 口径一致。
class TaskProgressStore {
  final String path;
  static const int maxEntries = 12;
  final Map<String, ProgressSnapshot> _map = {};

  TaskProgressStore(this.path) {
    _load();
  }

  void _load() {
    try {
      final f = File(path);
      if (!f.existsSync()) return;
      final data = jsonDecode(f.readAsStringSync());
      if (data is! List) return;
      for (final raw in data) {
        if (raw is Map) {
          final e = ProgressSnapshot.fromJson(Map<String, dynamic>.from(raw));
          if (e.id.isNotEmpty) _map[e.id] = e;
        }
      }
    } catch (_) {}
  }

  List<ProgressSnapshot> snapshots() {
    final list = _map.values.toList()
      ..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    return List.unmodifiable(list);
  }

  void upsert({
    required String id,
    required String label,
    required double? progress,
    required String status,
    DateTime? startedAt,
    String? phase,
  }) {
    if (id.isEmpty) return;
    final now = DateTime.now();
    final old = _map[id];
    _map[id] = ProgressSnapshot(
      id: id,
      label: label,
      progress: progress,
      status: status,
      startedAt: startedAt ?? old?.startedAt ?? now,
      updatedAt: now,
      phase: phase ?? old?.phase,
    );
    _prune();
    save();
  }

  void remove(String id) {
    if (_map.remove(id) == null) return;
    save();
  }

  void clear() {
    _map.clear();
    save();
  }

  void _prune() {
    if (_map.length <= maxEntries) return;
    final sorted = _map.values.toList()
      ..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    _map.clear();
    for (final e in sorted.take(maxEntries)) {
      _map[e.id] = e;
    }
  }

  void save() => _writeJsonAtomically(
        path,
        snapshots().map((e) => e.toJson()).toList(),
      );
}

void _writeJsonAtomically(String path, Object value) {
  try {
    final f = File(path);
    f.parent.createSync(recursive: true);
    final tmp = '$path.tmp';
    File(tmp).writeAsStringSync(jsonEncode(value));
    if (f.existsSync()) f.deleteSync();
    File(tmp).renameSync(path);
  } catch (_) {}
}
