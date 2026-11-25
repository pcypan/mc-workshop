// 用真实模组语言文件（en_us）检验「模糊预填」的实际产出质量。
//
// 语料来自用户 mods 目录里 26 个真实 jar 的 en_us.json / en_us.lang（8,541 条），
// 词库用真实生效词库（内置 + 用户）。
//
// 用法：dart run tool/probe_corpus.dart <corpus.json> <glossary.json>
import 'dart:convert';
import 'dart:io';

import 'package:mc_localizer_flutter/core/glossary.dart';
import 'package:mc_localizer_flutter/core/mixed_lang.dart';

final _asciiWord = RegExp(r"[A-Za-z][A-Za-z'\-]{2,}");
final _cjk = RegExp(r'[\u4e00-\u9fff]');

/// 判据 R1：输出里存在「长度 ≥3 的 ASCII 词」，且该词不是原文中
/// 保留的专有名词短语的一部分。这里用一个粗糙但可解释的近似：
/// 该词在原文里以**全小写形态**出现在句中（说明它是普通行文而非专名）。
///
/// 判据 R2：输出仍是「中文 + 空格 + 英文词」交错，即替换只覆盖了一部分。
void main(List<String> args) {
  final corpusPath = args.isNotEmpty ? args[0] : 'corpus.json';
  final glossaryPath = args.length > 1 ? args[1] : '';
  final corpus = (jsonDecode(File(corpusPath).readAsStringSync()) as Map)
      .map((k, v) => MapEntry(k as String, v as String));
  final user = glossaryPath.isEmpty
      ? <String, String>{}
      : (jsonDecode(File(glossaryPath).readAsStringSync()) as Map)
          .map((k, v) => MapEntry(k as String, v as String));
  final g = getEffectiveGlossary(user);

  final flat = <String, String>{
    for (final e in corpus.entries) e.key: e.value,
  };
  final sw = Stopwatch()..start();
  final (prefilled, remaining, fuzzy) =
      applyGlossaryFuzzy(flat, g, useFuzzy: true);
  sw.stop();

  stdout.writeln('语料 ${corpus.length} 条 · 生效词库 ${g.length} 条 · 耗时 ${sw.elapsedMilliseconds} ms');
  stdout.writeln('  词库精确命中 : ${prefilled.length - fuzzy.length}');
  stdout.writeln('  模糊预填     : ${fuzzy.length}');
  stdout.writeln('  退回引擎     : ${remaining.length}');
  stdout.writeln('');

  // 只看模糊预填那部分：这是「不经过引擎直接写盘」的集合
  var withAscii = 0;
  var withCjk = 0;
  final suspicious = <MapEntry<String, String>>[];
  for (final k in fuzzy) {
    final src = flat[k] ?? '';
    final out = prefilled[k] ?? '';
    if (!_cjk.hasMatch(out)) continue; // 纯英文 → 属未译，另论
    withCjk++;
    final m = _asciiWord.firstMatch(out);
    if (m == null) continue;
    withAscii++;
    if (!hasResidualEnglish(src, out)) {
      suspicious.add(MapEntry(src, out));
    }
  }
  stdout.writeln('模糊预填中：含中文 $withCjk 条，其中仍残留 ASCII 词 $withAscii 条');
  stdout.writeln('现有判据（mixed_lang）未拦下的：${suspicious.length} 条');
  stdout.writeln('');
  for (final e in suspicious.take(60)) {
    stdout.writeln('  原: ${e.key}');
    stdout.writeln('  出: ${e.value}');
  }
}
