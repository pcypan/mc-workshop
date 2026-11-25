// 诊断「拼装产出的别扭中文」：把模糊预填的结果逐条列出，
// 并标出它由哪些词条拼成，方便人工判断哪些是真正的问题。
//
// 用法：dart run tool/probe_compose.dart <corpus.json> <glossary.json>
import 'dart:convert';
import 'dart:io';

import 'package:mc_localizer_flutter/core/glossary.dart';

void main(List<String> args) {
  final corpusPath = args[0];
  final glossaryPath = args.length > 1 ? args[1] : '';
  final corpus = (jsonDecode(File(corpusPath).readAsStringSync()) as Map)
      .map((k, v) => MapEntry(k as String, v as String));
  final user = glossaryPath.isEmpty
      ? <String, String>{}
      : (jsonDecode(File(glossaryPath).readAsStringSync()) as Map)
          .map((k, v) => MapEntry(k as String, v as String));
  final g = getEffectiveGlossary(user);

  final (prefilled, pending, fuzzy) =
      applyGlossaryFuzzy(corpus, g, useFuzzy: true);

  // 只关注「模糊命中」的，且原文含空格（多词，说明是拼出来的）
  final multi = fuzzy.where((k) => corpus[k]!.contains(' ')).toList()..sort();
  stdout.writeln('模糊预填 ${fuzzy.length} 条，其中多词原文 ${multi.length} 条\n');

  // 统计：输出里每个中文片段对应哪个英文词条
  final cjkRun = RegExp(r'[\u4e00-\u9fff]+');
  final hits = <String, int>{};
  for (final k in multi) {
    final en = corpus[k]!;
    final zh = prefilled[k]!;
    // 找出被替换的英文词条
    final used = <String>[];
    for (final t in g.keys) {
      if (t.contains(' ') || t.length < 3) continue;
      if (RegExp('\\b${RegExp.escape(t)}\\b').hasMatch(en)) {
        used.add(t);
      }
    }
    if (used.isNotEmpty) {
      hits['${used.join(' + ')}  →  ${used.map((t) => g[t]).join('')}'] =
          (hits['${used.join(' + ')}  →  ${used.map((t) => g[t]).join('')}'] ??
                  0) +
              1;
    }
    stdout.writeln('  $en');
    stdout.writeln('    → $zh   [${cjkRun.allMatches(zh).length} 段中文]');
  }

  stdout.writeln('\n---- 拼装组合频次（前 40）----');
  final sorted = hits.entries.toList()
    ..sort((a, b) => b.value.compareTo(a.value));
  for (final e in sorted.take(40)) {
    stdout.writeln('  ${e.value.toString().padLeft(3)} × ${e.key}');
  }
  stdout.writeln('\n待译 ${pending.length} 条');
}
