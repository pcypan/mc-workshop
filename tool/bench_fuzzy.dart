// 模糊替换性能基准（一次性验证用，不进入测试套件）。
// 用法：dart run tool/bench_fuzzy.dart <glossary.json>
import 'dart:convert';
import 'dart:io';

import 'package:mc_localizer_flutter/core/glossary.dart';

void main(List<String> args) {
  final path = args.isNotEmpty
      ? args[0]
      : '${Platform.environment['APPDATA']}/com.example/mc_localizer_flutter/glossary.json';
  final g = (jsonDecode(File(path).readAsStringSync()) as Map)
      .map((k, v) => MapEntry(k as String, v as String));

  // 构造一批典型待译文本：混合大小写、句中短语、含标识符
  final samples = <String>[
    'Obtained by smelting Elemental Echoes in a blast furnace.',
    'Use the Obsidian to craft a Nether Portal Frame quickly',
    'Press Shift to Sprint while holding the Wither Star',
    'Craft a Redstone Comparator with three Stone and a Quartz',
    'Only a single item can be placed inside this container',
    'Hello {player.name}, you have %s new mail',
    'config pehkui:eye_height value',
    'The machine will process items at a rate of %d per tick',
    'Warning: this action cannot be undone',
    'Right-click to open the crafting grid',
  ];
  final flat = <String, String>{
    for (var i = 0; i < 400; i++) 'k$i': samples[i % samples.length],
  };

  // 预热
  applyGlossaryFuzzy({'k': 'warm up'}, g, useFuzzy: true);

  final sw = Stopwatch()..start();
  final (prefilled, remaining, fuzzy) = applyGlossaryFuzzy(flat, g, useFuzzy: true);
  sw.stop();

  stdout.writeln('词库 ${g.length} 条，样本 ${flat.length} 条');
  stdout.writeln('耗时 ${sw.elapsedMilliseconds} ms '
      '(${(sw.elapsedMilliseconds / flat.length).toStringAsFixed(2)} ms/条)');
  stdout.writeln('预填 ${prefilled.length} · 待译 ${remaining.length} · 其中模糊 ${fuzzy.length}');
}
