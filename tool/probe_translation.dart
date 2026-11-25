// 翻译质量「错误形态」探针（一次性排查用，不进入测试套件）。
//
// 目的：不靠读代码推断，而是把各类已知错误形态的句子喂进真实流水线，
// 看哪些被拦下、哪些仍会作为「译文」写出去。
//
// 用法：dart run tool/probe_translation.dart [glossary.json]
import 'dart:convert';
import 'dart:io';

import 'package:mc_localizer_flutter/core/glossary.dart';
import 'package:mc_localizer_flutter/core/mixed_lang.dart';

/// 受控词库：只放少量术语，模拟「真实词库只覆盖了部分术语」的情形。
const _g = <String, String>{
  'Crafting Table': '工作台',
  'Stone': '石头',
  'Obsidian': '黑曜石',
  'Redstone': '红石',
  'Comparator': '比较器',
  'Nether': '下界',
  'Portal': '传送门',
  'Furnace': '熔炉',
  'Pickaxe': '镐',
  'Diamond': '钻石',
  'Ingot': '锭',
  'Sprint': '疾跑',
  'Wither Star': '凋灵之星',
};

class _Case {
  final String label;
  final String en;
  _Case(this.label, this.en);
}

void main(List<String> args) {
  // 真实词库只用来统计规模，不参与受控实验
  final path = args.isNotEmpty
      ? args[0]
      : '${Platform.environment['APPDATA']}/com.example/mc_localizer_flutter/glossary.json';
  Map<String, String> real = {};
  if (File(path).existsSync()) {
    real = (jsonDecode(File(path).readAsStringSync()) as Map)
        .map((k, v) => MapEntry(k as String, v as String));
  }

  final cases = <_Case>[
    // ── 形态 A：全小写散文片段残留（已确认可拦）
    _Case('A1 全小写虚词短语', 'Only single item can be used in this slot'),
    _Case('A2 句中小写短语', 'The machine is not supported by this version'),
    // ── 形态 B：单个首字母大写英文修饰语 + 中文（闸门盲区）
    _Case('B1 分词 -ed', 'Compressed Stone'),
    _Case('B2 分词 -ated', 'Concentrated Obsidian'),
    _Case('B3 形容词 -ed', 'Advanced Crafting Table'),
    _Case('B4 分词 -ing', 'Smelting Furnace'),
    _Case('B5 比较级', 'Deeper Stone'),
    _Case('B6 形容词 -ous', 'Luminous Obsidian'),
    // ── 形态 C：整句完全未命中（应退回引擎，不得写成半成品）
    _Case('C1 完全未收录', 'This block cannot be broken by hand'),
    // ── 形态 D：术语大小写不一致（已修）
    _Case('D1 句中全小写术语', 'Obtained by smelting in a furnace'),
    // ── 形态 E：合法残留（必须放行，否则误杀）
    _Case('E1 专名 + 中文', 'Apocalyptium Chestplate'),
    _Case('E2 缩写', '按 ALT 查看 JEI 配方'),
    _Case('E3 注册表 ID', 'pehkui:eye_height 配置'),
  ];

  stdout.writeln('受控词库 ${_g.length} 条；真实词库 ${real.length} 条（仅统计）');
  stdout.writeln('');

  var leaked = 0;
  for (final c in cases) {
    final (prefilled, remaining, fuzzy) = applyGlossaryFuzzy(
      {'k': c.en},
      _g,
      useFuzzy: true,
    );
    final out = prefilled['k'];
    final accepted = out != null;
    final residual = accepted ? findResidualEnglish(c.en, out) : const <String>[];
    final verdict = !accepted
        ? '退回引擎'
        : (residual.isEmpty ? '✅ 作为译文写出' : '✅ 判半翻后拦下');
    if (accepted) leaked++;
    stdout.writeln('[${c.label}]');
    stdout.writeln('  原文: ${c.en}');
    stdout.writeln('  产出: ${out ?? '(无，进 remaining)'}');
    stdout.writeln('  判定: $verdict'
        '${residual.isEmpty ? '' : '  残留=$residual'}'
        '${fuzzy.contains('k') ? '  [模糊路径]' : ''}');
    stdout.writeln('');
  }

  // 顺便看格式符注入闸门
  stdout.writeln('── 格式符注入闸门 ──');
  final inject = applyGlossaryFuzzy(
    {'k': 'Deals damage and heals you for that much'},
    {'Deals damage': '造成 %d 点伤害'},
    useFuzzy: true,
  );
  stdout.writeln('  注入尝试产出: ${inject.$1['k'] ?? '(已拦，进 remaining)'}');

  stdout.writeln('');
  stdout.writeln('合计仍被当作译文的样例：$leaked / ${cases.length}');
}
