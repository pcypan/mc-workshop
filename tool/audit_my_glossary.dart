// 用应用自带的 auditGlossary 跑真实词库，输出各类问题分布与样例。
// 用法：dart run tool/audit_my_glossary.dart [glossary.json]
import 'dart:convert';
import 'dart:io';

import 'package:mc_localizer_flutter/core/glossary_audit.dart';

String cut(String s, [int n = 90]) => s.length > n ? s.substring(0, n) : s;

void main(List<String> args) {
  final path = args.isNotEmpty
      ? args[0]
      : '${Platform.environment['APPDATA']}/com.example/mc_localizer_flutter/glossary.json';
  final raw = jsonDecode(File(path).readAsStringSync()) as Map;
  final g = raw.map((k, v) => MapEntry(k as String, v as String));

  final sw = Stopwatch()..start();
  final r = auditGlossary(g);
  sw.stop();

  stdout.writeln('词库 $path');
  stdout.writeln('条数 ${g.length}，单词 ${r.stats.words}，短语 ${r.stats.phrases}');
  stdout.writeln('重复术语组 ${r.stats.duplicateGroups}，可合并 ${r.stats.duplicateExtra}');
  stdout.writeln('审计耗时 ${sw.elapsedMilliseconds} ms');
  stdout.writeln('');
  final sorted = r.counts.entries.where((e) => e.value > 0).toList()
    ..sort((a, b) => b.value.compareTo(a.value));
  for (final e in sorted) {
    stdout.writeln('  ${e.key.label}  ${e.value}');
  }
  stdout.writeln('');
  stdout.writeln('---- 明细（每类最多 8 条）----');
  final shown = <GlossaryIssueKind, int>{};
  for (final i in r.issues) {
    final n = shown[i.kind] ?? 0;
    if (n >= 8) continue;
    shown[i.kind] = n + 1;
    stdout.writeln('[${i.kind.label}] ${cut(i.key)}');
    if (i.detail.isNotEmpty) stdout.writeln('    ${cut(i.detail)}');
  }
}
