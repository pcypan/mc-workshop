// ignore_for_file: avoid_print
// 端点切换验证探针：直接读取软件运行目录的 config.json，构造 OpenAiConfig，
// 走真实的 translateOpenai（worker 池 + 占位符校验）翻译一批词条。
// 运行：dart run tool/api_switch_probe.dart
import 'dart:convert';
import 'dart:io';

import 'package:mc_localizer_flutter/core/openai_translate.dart';

const _terms = [
  'Diamond Sword', 'Crafting Table', 'Furnace', 'Creeper', 'Zombie',
  'Pickaxe', 'Redstone', 'Enchantment', 'Spawn', 'GUI',
  'Iron Ingot', 'Golden Apple', 'Ender Pearl', 'Nether Portal', 'Obsidian',
  'Cobblestone', 'Wooden Planks', 'Torch', 'Chest', 'Anvil',
  'Brewing Stand', 'Experience Bottle', 'Emerald', 'Lapis Lazuli', 'Bookshelf',
  'Enabled', 'Disabled', 'Yes', 'No', 'Cancel',
  'Save', 'Load', 'Settings', 'Search', 'Close',
  'Installed Mods', 'Mod List', 'Version', 'Author', 'Description',
];

Future<void> main() async {
  final file = File(
    r'C:\Users\asus\AppData\Roaming\com.example\mc_localizer_flutter\config.json',
  );
  final data = jsonDecode(await file.readAsString()) as Map<String, dynamic>;
  final cfg = OpenAiConfig(
    apiKey: data['openaiKey'] as String? ?? '',
    baseUrl: data['openaiBase'] as String? ?? '',
    model: data['openaiModel'] as String? ?? '',
    temperature: (data['temperature'] as num?)?.toDouble() ?? 0.3,
    systemPrompt: data['systemPrompt'] as String? ?? defaultSystemPrompt,
    maxWorkers: data['maxWorkers'] as int? ?? 4,
    timeoutSeconds: data['timeoutSeconds'] as int? ?? 120,
  );
  print('读取配置：base=${cfg.baseUrl} model=${cfg.model} '
      'key长度=${cfg.apiKey.length} workers=${cfg.maxWorkers}');
  final flat = {for (final t in _terms) t: t};
  final sw = Stopwatch()..start();
  final (tr, warnings) = await translateOpenai(flat, cfg);
  sw.stop();
  final nonEmpty = tr.values.where((v) => v.isNotEmpty).length;
  final unchangedEntries = tr.entries.where((e) => e.value == e.key).toList();
  print('耗时 ${sw.elapsedMilliseconds}ms | 译文 ${tr.length}/${flat.length} '
      '| 非空 $nonEmpty | 保留原文 ${unchangedEntries.length} '
      '| warnings ${warnings.length}');
  if (unchangedEntries.isNotEmpty) {
    // 个别短词（如 GUI）模型可能原样返回；软件会回填原文且不写缓存，
    // 属模型质量差异而非端点故障，单独列出便于比对不同模型。
    print('保留原文词条：${unchangedEntries.map((e) => e.key).join('，')}');
  }
  print('样例：${tr.entries.take(5).map((e) => '${e.key} → ${e.value}').join('，')}');
  for (final w in warnings.take(3)) {
    print('  警告：$w');
  }
  // 判定只看「全部返回 + 无警告」；保留原文是质量指标，不作为端点可用性断言。
  final ok = tr.length == flat.length && warnings.isEmpty;
  print(ok
      ? '结论：软件代码路径可用，端点切换生效'
          '${unchangedEntries.isEmpty ? '' : '（${unchangedEntries.length} 条短词未译，属质量差异）'}'
      : '结论：存在异常，请检查');
}
