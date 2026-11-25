// ignore_for_file: avoid_print
// 术语库「全部」视图排序/搜索过滤性能探针。
// 对比：旧路径（每次构建并重排命中集）vs 新路径（排序基底缓存 + 顺序过滤）。
// 运行：dart run tool/glossary_sort_bench.dart
import 'dart:convert';
import 'dart:io';

import 'package:mc_localizer_flutter/core/builtin_glossary.dart';
import 'package:mc_localizer_flutter/core/glossary_audit.dart';

class _Entry {
  final String en;
  final String zh;
  final String source;
  const _Entry(this.en, this.zh, this.source);
}

List<_Entry> _buildSorted(
  Map<String, String> user,
  Set<String> ignore,
  GlossarySort sort,
) {
  final entries = <_Entry>[];
  for (final e in user.entries) {
    entries.add(_Entry(e.key, e.value, 'user'));
  }
  for (final e in builtinGlossary.entries) {
    final overridden = user.containsKey(e.key);
    entries.add(
      _Entry(
        e.key,
        e.value,
        overridden
            ? '内置(已覆盖)'
            : ignore.contains(e.key)
            ? '内置(已忽略)'
            : '内置',
      ),
    );
  }
  entries.sort((a, b) => compareTerms(a.en, a.zh, b.en, b.zh, sort));
  return entries;
}

List<_Entry> _filter(List<_Entry> base, String q) {
  final ql = q.toLowerCase();
  return base.where((e) => e.en.toLowerCase().contains(ql)).toList();
}

void main() {
  Map<String, String> user = const {};
  final path =
      '${Platform.environment['APPDATA']}/com.example/mc_localizer_flutter/glossary.json';
  if (File(path).existsSync()) {
    final raw = jsonDecode(File(path).readAsStringSync()) as Map;
    user = {
      for (final e in raw.entries)
        e.key.toString(): e.value.toString(),
    };
  }
  print('样本：内置 ${builtinGlossary.length} + 用户 ${user.length} 条');
  const sort = GlossarySort.enAsc;
  const queries = ['block', 'ore', 'craft', 'iron', 'stone'];

  // 旧路径：每次搜索都从零构建 + 全量排序 + 过滤。
  final swOld = Stopwatch()..start();
  for (final q in queries) {
    final base = _buildSorted(user, const {}, sort);
    _filter(base, q);
  }
  swOld.stop();

  // 新路径：排序基底只建一次，后续搜索是纯顺序过滤。
  final swBuild = Stopwatch()..start();
  final cached = _buildSorted(user, const {}, sort);
  swBuild.stop();
  final swNew = Stopwatch()..start();
  for (final q in queries) {
    _filter(cached, q);
  }
  swNew.stop();

  print(
    '旧（每次重排）：5 次搜索 ${swOld.elapsedMilliseconds} ms'
    '（约 ${(swOld.elapsedMilliseconds / 5).toStringAsFixed(0)} ms/次）',
  );
  print(
    '新（首次排序 + 缓存过滤）：构建 ${swBuild.elapsedMilliseconds} ms'
    ' + 5 次过滤 ${swNew.elapsedMilliseconds} ms'
    '（后续约 ${(swNew.elapsedMilliseconds / 5).toStringAsFixed(0)} ms/次）',
  );
  final saved = swOld.elapsedMilliseconds -
      (swBuild.elapsedMilliseconds + swNew.elapsedMilliseconds);
  print(
    '5 次搜索节省 $saved ms（${(100 * saved / swOld.elapsedMilliseconds).toStringAsFixed(1)}%）',
  );
}
