/// 汉化工坊翻译会话快照：把扫描/翻译进度持久化到磁盘，
/// 应用关闭或崩溃后可恢复，接着翻译/校对/导出，不必从头再来。
library;

import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'lang_parser.dart' show LangMeta;
import 'localizer.dart' show LocalizationPrep;
import 'quality.dart' show QualityReport, QcIssue, QcSummary, checkQuality;
import 'workshop_localizer.dart'
    show WorkshopEntry, WorkshopEntryStatus;

const int _sessionVersion = 1;

/// 会话快照的元信息（供启动时判断是否值得提示恢复）。
class WorkshopSessionInfo {
  final int savedAtMs;
  final int entryCount;
  final int translatedKeys;
  final int failedKeys;
  final bool completed;
  final String inputDir;

  const WorkshopSessionInfo({
    required this.savedAtMs,
    required this.entryCount,
    required this.translatedKeys,
    required this.failedKeys,
    required this.completed,
    this.inputDir = '',
  });

  bool get hasPendingWork => !completed && translatedKeys > 0;

  DateTime get savedAt =>
      DateTime.fromMillisecondsSinceEpoch(savedAtMs, isUtc: true).toLocal();
}

/// 从 dataDir 推导会话文件路径。
String workshopSessionPath(String dataDir) =>
    '$dataDir${Platform.pathSeparator}workshop_session.json';

Map<String, String> _strMap(dynamic v) {
  if (v is! Map) return const <String, String>{};
  return v.map((k, value) => MapEntry('$k', '$value'));
}

Map<String, dynamic> _mapToJson(Map<String, String> m) => m.map((k, v) => MapEntry(k, v));

String _statusName(WorkshopEntryStatus s) => switch (s) {
      WorkshopEntryStatus.scanned => 'scanned',
      WorkshopEntryStatus.running => 'running',
      WorkshopEntryStatus.done => 'done',
      WorkshopEntryStatus.failed => 'failed',
    };

WorkshopEntryStatus _statusFrom(String? name) => switch (name) {
      'running' => WorkshopEntryStatus.running,
      'done' => WorkshopEntryStatus.done,
      'failed' => WorkshopEntryStatus.failed,
      _ => WorkshopEntryStatus.scanned,
    };

Map<String, dynamic> _prepToJson(LocalizationPrep p) => {
      'jarPath': p.jarPath,
      'sourceEntry': p.sourceEntry,
      'meta': {
        'type': p.meta.type,
        'nested': p.meta.nested,
        'order': p.meta.order,
        'encoding': p.meta.encoding,
        'bom': p.meta.bom,
      },
      'baseFlat': _mapToJson(p.baseFlat),
      'baseTranslations': _mapToJson(p.baseTranslations),
      'prefilled': _mapToJson(p.prefilled),
      'remaining': _mapToJson(p.remaining),
      'extraZh': _mapToJson(p.extraZh),
    };

LocalizationPrep? _prepFromJson(dynamic v) {
  if (v is! Map) return null;
  final metaMap = v['meta'];
  final meta = metaMap is Map
      ? LangMeta(
          type: '${metaMap['type'] ?? 'json'}',
          nested: metaMap['nested'] == true,
          order: (metaMap['order'] as List? ?? const [])
              .map((e) => '$e')
              .toList(),
          encoding: '${metaMap['encoding'] ?? 'utf-8'}',
          bom: metaMap['bom'] == true,
        )
      : LangMeta(type: 'json');
  return LocalizationPrep(
    jarPath: '${v['jarPath'] ?? ''}',
    sourceEntry: '${v['sourceEntry'] ?? ''}',
    meta: meta,
    baseFlat: _strMap(v['baseFlat']),
    baseTranslations: _strMap(v['baseTranslations']),
    prefilled: _strMap(v['prefilled']),
    remaining: _strMap(v['remaining']),
    extraZh: _strMap(v['extraZh']),
  );
}

Map<String, dynamic> _qcToJson(QualityReport qc) => {
      'issues': qc.issues
          .map(
            (i) => {
              'key': i.key,
              'en': i.en,
              'zh': i.zh,
              'type': i.type,
              'severity': i.severity,
              'detail': i.detail,
            },
          )
          .toList(),
    };

QualityReport? _qcFromJson(dynamic v) {
  if (v is! Map) return null;
  final issues = (v['issues'] as List? ?? const [])
      .whereType<Map>()
      .map(
        (m) => QcIssue(
          key: '${m['key'] ?? ''}',
          en: '${m['en'] ?? ''}',
          zh: '${m['zh'] ?? ''}',
          type: '${m['type'] ?? ''}',
          severity: '${m['severity'] ?? ''}',
          detail: '${m['detail'] ?? ''}',
        ),
      )
      .toList();
  // summary 由 checkQuality 重新生成更省存储，但原文/译文可能已改，
  // 这里用 issues 重建一个等价 summary 保证徽标数字不丢。
  final counts = <String, int>{'error': 0, 'warn': 0, 'info': 0};
  for (final i in issues) {
    counts[i.severity] = (counts[i.severity] ?? 0) + 1;
  }
  final summary = QcSummary(
    total: issues.length,
    translated: issues.length,
    untranslated: 0,
    coverage: 100,
    issueTotal: issues.length,
  )..counts.addAll(counts);
  return QualityReport(issues: issues, summary: summary);
}

/// 会话载荷：条目 + 恢复所需的配置快照。
///
/// 后台隔离序列化时，[entries] 内的条目必须已是不可变深拷贝；否则后台 isolate
/// 读取到正在更新的译文/失败键，可能产生半截 JSON。
class WorkshopSessionData {
  final List<WorkshopEntry> entries;
  final String inputDir;
  final String outputPath;
  final String mcVersion;
  final String instanceDir;
  final String backendName;
  final String modeName;
  final int savedAtMs;
  final bool completed;

  WorkshopSessionData({
    required this.entries,
    required this.inputDir,
    required this.outputPath,
    required this.mcVersion,
    required this.instanceDir,
    required this.backendName,
    required this.modeName,
    required this.savedAtMs,
    this.completed = false,
  });

  /// 复制一份用于后台隔离落盘：列表、译文、失败键、警告均不可变。
  factory WorkshopSessionData.snapshot(
    List<WorkshopEntry> entries, {
    required String inputDir,
    required String outputPath,
    required String mcVersion,
    required String instanceDir,
    required String backendName,
    required String modeName,
    required int savedAtMs,
    bool completed = false,
  }) {
    final snapshot = entries.map((e) {
      final copy = WorkshopEntry(
        e.path,
        prep: e.prep,
        status: e.status,
        detail: e.detail,
      )
        ..selected = e.selected
        ..namespace = e.namespace
        ..doneKeys = e.doneKeys
        ..totalKeys = e.totalKeys
        ..existingKeys = e.existingKeys
        ..prefilledKeys = e.prefilledKeys
        ..remainingKeys = e.remainingKeys
        ..qc = e.qc;
      copy.translations.addAll(Map.unmodifiable(e.translations));
      copy.failedKeys.addAll(Map.unmodifiable(e.failedKeys));
      copy.warnings = List.unmodifiable(e.warnings);
      return copy;
    }).toList(growable: false);
    return WorkshopSessionData(
      entries: List.unmodifiable(snapshot),
      inputDir: inputDir,
      outputPath: outputPath,
      mcVersion: mcVersion,
      instanceDir: instanceDir,
      backendName: backendName,
      modeName: modeName,
      savedAtMs: savedAtMs,
      completed: completed,
    );
  }

  WorkshopSessionInfo get info => WorkshopSessionInfo(
        savedAtMs: savedAtMs,
        entryCount: entries.length,
        translatedKeys: entries.fold(0, (s, e) => s + e.doneKeys),
        failedKeys: entries.fold(0, (s, e) => s + e.failedKeys.length),
        completed: completed,
        inputDir: inputDir,
      );
}

/// 把当前条目与配置写成会话快照（原子替换，避免写一半崩溃损坏文件）。
String saveWorkshopSession(
  String dataDir,
  WorkshopSessionData data, {
  String? path,
}) {
  final target = path ?? workshopSessionPath(dataDir);
  final file = File(target);
  file.parent.createSync(recursive: true);
  final payload = <String, dynamic>{
    'version': _sessionVersion,
    'savedAt': data.savedAtMs,
    'completed': data.completed,
    'inputDir': data.inputDir,
    'outputPath': data.outputPath,
    'mcVersion': data.mcVersion,
    'instanceDir': data.instanceDir,
    'backend': data.backendName,
    'mode': data.modeName,
    'entries': data.entries.map((e) {
      return <String, dynamic>{
        'path': e.path,
        'namespace': e.namespace,
        'selected': e.selected,
        'status': _statusName(e.status),
        'detail': e.detail,
        'warnings': e.warnings,
        'translations': _mapToJson(e.translations),
        'failedKeys': _mapToJson(e.failedKeys),
        'doneKeys': e.doneKeys,
        'totalKeys': e.totalKeys,
        'existingKeys': e.existingKeys,
        'prefilledKeys': e.prefilledKeys,
        'remainingKeys': e.remainingKeys,
        'prep': e.prep == null ? null : _prepToJson(e.prep!),
        'qc': e.qc == null ? null : _qcToJson(e.qc!),
      };
    }).toList(),
  };
  final bytes = utf8.encode(const JsonEncoder.withIndent('  ').convert(payload));
  final tmp = File('$target.tmp');
  tmp.writeAsBytesSync(bytes, flush: true);
  // Windows 上 rename 覆盖已存在文件需要先删目标。
  if (file.existsSync()) file.deleteSync();
  tmp.renameSync(target);
  return target;
}

/// 读取会话信息（只解析头部，不重建全部条目）。坏文件返回 null。
WorkshopSessionInfo? readWorkshopSessionInfo(String dataDir, {String? path}) {
  final file = File(path ?? workshopSessionPath(dataDir));
  if (!file.existsSync()) return null;
  try {
    final m = jsonDecode(file.readAsStringSync());
    if (m is! Map || m['version'] != _sessionVersion) return null;
    final entries = m['entries'];
    if (entries is! List) return null;
    var translated = 0;
    var failed = 0;
    for (final e in entries) {
      if (e is! Map) continue;
      translated += (e['doneKeys'] as num?)?.toInt() ?? 0;
      failed += _strMap(e['failedKeys']).length;
    }
    return WorkshopSessionInfo(
      savedAtMs: (m['savedAt'] as num?)?.toInt() ??
          DateTime.now().millisecondsSinceEpoch,
      entryCount: entries.length,
      translatedKeys: translated,
      failedKeys: failed,
      completed: m['completed'] == true,
      inputDir: '${m['inputDir'] ?? ''}',
    );
  } catch (_) {
    return null;
  }
}

WorkshopSessionData? _sessionDataFromJson(Map<dynamic, dynamic> m) {
  if (m['version'] != _sessionVersion) return null;
  final list = m['entries'];
  if (list is! List) return null;
  final entries = <WorkshopEntry>[];
  for (final item in list) {
    if (item is! Map) continue;
    final e = WorkshopEntry(
      '${item['path'] ?? ''}',
      prep: _prepFromJson(item['prep']),
      status: _statusFrom('${item['status'] ?? ''}'),
      detail: '${item['detail'] ?? ''}',
    );
    e.selected = item['selected'] != false;
    e.namespace = item['namespace'] is String
        ? item['namespace'] as String
        : null;
    e.translations.addAll(_strMap(item['translations']));
    e.failedKeys.addAll(_strMap(item['failedKeys']));
    e.warnings = (item['warnings'] as List? ?? const [])
        .map((w) => '$w')
        .toList();
    e.doneKeys = (item['doneKeys'] as num?)?.toInt() ?? 0;
    e.totalKeys = (item['totalKeys'] as num?)?.toInt() ?? 0;
    e.existingKeys = (item['existingKeys'] as num?)?.toInt() ?? 0;
    e.prefilledKeys = (item['prefilledKeys'] as num?)?.toInt() ?? 0;
    e.remainingKeys = (item['remainingKeys'] as num?)?.toInt() ?? 0;
    // running 态是崩溃中断的证据：恢复为 scanned 以便重新翻译未完成键。
    if (e.status == WorkshopEntryStatus.running) {
      e.status = WorkshopEntryStatus.scanned;
    }
    final qcJson = item['qc'];
    if (qcJson != null) {
      e.qc = _qcFromJson(qcJson);
    } else if (e.prep != null) {
      e.qc = checkQuality(e.prep!.baseFlat, e.translations);
    }
    entries.add(e);
  }
  return WorkshopSessionData(
    entries: entries,
    inputDir: '${m['inputDir'] ?? ''}',
    outputPath: '${m['outputPath'] ?? ''}',
    mcVersion: '${m['mcVersion'] ?? ''}',
    instanceDir: '${m['instanceDir'] ?? ''}',
    backendName: '${m['backend'] ?? ''}',
    modeName: '${m['mode'] ?? ''}',
    savedAtMs: (m['savedAt'] as num?)?.toInt() ??
        DateTime.now().millisecondsSinceEpoch,
    completed: m['completed'] == true,
  );
}

/// 完整加载会话（重建 WorkshopEntry，可直接继续翻译/导出）。
WorkshopSessionData? loadWorkshopSession(String dataDir, {String? path}) {
  final file = File(path ?? workshopSessionPath(dataDir));
  if (!file.existsSync()) return null;
  try {
    final m = jsonDecode(file.readAsStringSync());
    if (m is! Map) return null;
    return _sessionDataFromJson(m);
  } catch (_) {
    return null;
  }
}

/// 后台完整加载会话：读文件、JSON 解析与质检重算整段放 isolate，
/// 快照较大时也不阻塞 UI 事件循环。
Future<WorkshopSessionData?> loadWorkshopSessionAsync(
  String dataDir, {
  String? path,
}) =>
    Isolate.run(() => loadWorkshopSession(dataDir, path: path));

/// 删除会话快照（翻译全部完成并导出后调用）。
void clearWorkshopSession(String dataDir, {String? path}) {
  final file = File(path ?? workshopSessionPath(dataDir));
  if (file.existsSync()) {
    try {
      file.deleteSync();
    } catch (_) {}
  }
}
