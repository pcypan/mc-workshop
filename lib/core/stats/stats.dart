import 'dart:convert';
import 'dart:io';

/// A record of one localization session.
class StatsEntry {
  final DateTime time;
  final int mods; // number of jar files
  final int keys; // total key count
  final int translated; // keys actually translated
  final int glossaryHit; // keys from glossary
  final int durationMs; // elapsed ms
  final String source; // single / batch / modpack / download
  final String? detail; // extra info (mod name etc.)

  StatsEntry({
    required this.time,
    required this.mods,
    required this.keys,
    required this.translated,
    required this.glossaryHit,
    required this.durationMs,
    required this.source,
    this.detail,
  });

  Map<String, dynamic> toJson() => {
    'time': time.toIso8601String(),
    'mods': mods,
    'keys': keys,
    'translated': translated,
    'glossaryHit': glossaryHit,
    'durationMs': durationMs,
    'source': source,
    'detail': detail,
  };

  factory StatsEntry.fromJson(Map<String, dynamic> j) => StatsEntry(
    time:
        DateTime.tryParse(j['time'] as String? ?? '') ??
        DateTime.fromMillisecondsSinceEpoch(0),
    mods: (j['mods'] as num?)?.toInt() ?? 0,
    keys: (j['keys'] as num?)?.toInt() ?? 0,
    translated: (j['translated'] as num?)?.toInt() ?? 0,
    glossaryHit: (j['glossaryHit'] as num?)?.toInt() ?? 0,
    durationMs: (j['durationMs'] as num?)?.toInt() ?? 0,
    source: j['source'] as String? ?? '',
    detail: j['detail'] as String?,
  );
}

/// Stats store: append-only record + load + clear.
class StatsStore {
  final String path;
  StatsStore(this.path);

  static const int _maxEntries = 500;

  List<StatsEntry> _load() {
    try {
      if (!File(path).existsSync()) return [];
      final data = jsonDecode(File(path).readAsStringSync());
      if (data is! List) return [];
      return [
        for (final e in data)
          if (e is Map<String, dynamic>) StatsEntry.fromJson(e),
      ]..sort((a, b) => b.time.compareTo(a.time)); // newest first
    } catch (_) {
      return [];
    }
  }

  void _save(List<StatsEntry> entries) {
    try {
      File(path).writeAsStringSync(
        const JsonEncoder.withIndent('  ')
            .convert([for (final e in entries) e.toJson()]),
      );
    } catch (_) {}
  }

  /// Append one entry (persist to file).
  void record(StatsEntry e) {
    final list = _load();
    list.insert(0, e);
    if (list.length > _maxEntries) {
      list.removeRange(_maxEntries, list.length);
    }
    _save(list);
  }

  /// Read all entries (newest first).
  List<StatsEntry> loadAll() => _load();

  /// Clear all entries.
  void clear() => _save([]);
}
