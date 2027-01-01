// ignore_for_file: avoid_print
// 大批量翻译真实速度探针（2026-11-14）：
// 走软件自身链路 prepareBatchJars → translateBatchJars（跨 mod 去重合批）
// → translateOpenai（40 条/批 + cfg.maxWorkers 个 worker 消费队列）。
//
// 只调外部 API，不写任何 jar / 词库 / 缓存 / stats / mods 目录文件。
// 用法：
//   dart run tool/batch_speed_probe.dart                    # 24 个真实 jar，空词库
//   dart run tool/batch_speed_probe.dart --jars=3           # 冒烟
//   dart run tool/batch_speed_probe.dart --glossary=current # 用当前真实词库预填
import 'dart:convert';
import 'dart:io';

import 'package:mc_localizer_flutter/core/batch_localizer.dart';
import 'package:mc_localizer_flutter/core/jar_utils.dart';
import 'package:mc_localizer_flutter/core/openai_translate.dart';

const String _versionsDir =
    'D:/PCL2/蛊真人/电脑端 蛊真人 1.21.1(服务器+懒人包+解压既玩)'
    '/.minecraft/versions';
const List<String> _modsDirs = [
  '$_versionsDir/等价无尽机械 - PeojectE Avaritia Create/mods',
  '$_versionsDir/DeceasedCraft - Urban Zombie Apocalypse/mods',
];

String? _arg(List<String> args, String key) {
  for (final a in args) {
    if (a.startsWith('--$key=')) return a.substring(key.length + 3);
  }
  return null;
}

String _sec(int ms) => (ms / 1000).toStringAsFixed(1);

Future<void> main(List<String> args) async {
  final jarLimit = int.tryParse(_arg(args, 'jars') ?? '24') ?? 24;
  final glossaryMode = _arg(args, 'glossary') ?? 'empty';

  final appData = Platform.environment['APPDATA'] ?? '';
  final dataDir = '$appData/com.example/mc_localizer_flutter';
  final cfgData =
      jsonDecode(File('$dataDir/config.json').readAsStringSync())
          as Map<String, dynamic>;
  final cfg = OpenAiConfig(
    apiKey: cfgData['openaiKey'] as String? ?? '',
    baseUrl: cfgData['openaiBase'] as String? ?? '',
    model: cfgData['openaiModel'] as String? ?? '',
    temperature: (cfgData['temperature'] as num?)?.toDouble() ?? 0.3,
    systemPrompt: cfgData['systemPrompt'] as String? ?? defaultSystemPrompt,
    maxWorkers: cfgData['maxWorkers'] as int? ?? 4,
    timeoutSeconds: cfgData['timeoutSeconds'] as int? ?? 120,
  );
  final useFuzzy = cfgData['useFuzzy'] as bool? ?? true;

  print('=== 配置（读取软件真实 config.json）===');
  print('端点   ${cfg.baseUrl}');
  print('模型   ${cfg.model}');
  print('并发   ${cfg.maxWorkers} workers | 超时 ${cfg.timeoutSeconds}s '
      '| 批大小 $batchSize | 温度 ${cfg.temperature}');
  print('词库模式 $glossaryMode | jar 上限 $jarLimit | useFuzzy $useFuzzy');
  print('');

  // --- 阶段 0：收集确实含语言文件的真实 mod jar ---
  final jars = <String>[];
  for (final d in _modsDirs) {
    final dir = Directory(d);
    if (!dir.existsSync()) continue;
    for (final f in dir.listSync().whereType<File>()) {
      if (jars.length >= jarLimit) break;
      if (!f.path.endsWith('.jar') || f.path.endsWith('_zh_cn.jar')) continue;
      try {
        if (findLangFiles(f.path).isNotEmpty) jars.add(f.path);
      } catch (_) {
        // 损坏的 jar 跳过
      }
    }
    if (jars.length >= jarLimit) break;
  }
  if (jars.isEmpty) {
    print('未找到含语言文件的样本 jar，退出');
    exitCode = 1;
    return;
  }

  Map<String, String> glossary = const {};
  if (glossaryMode == 'current') {
    final gf = File('$dataDir/glossary.json');
    if (gf.existsSync()) {
      final raw = jsonDecode(gf.readAsStringSync()) as Map;
      glossary = {
        for (final e in raw.entries) e.key.toString(): e.value.toString(),
      };
    }
  }
  print('=== 样本 ===');
  print('真实 jar ${jars.length} 个 | 词库 ${glossary.length} 条');

  // --- 阶段 1：解析 + 词库预填（软件真实实现）---
  final prepSw = Stopwatch()..start();
  final prepared = await prepareBatchJars(
    jars,
    glossary: glossary,
    useFuzzy: useFuzzy,
  );
  prepSw.stop();
  var totalKeys = 0;
  var prefilled = 0;
  var remaining = 0;
  for (final p in prepared.ok) {
    totalKeys += p.prep.baseFlat.length;
    prefilled += p.prep.prefilled.length;
    remaining += p.prep.remaining.length;
  }
  print('解析 ${prepSw.elapsedMilliseconds}ms | 成功 ${prepared.ok.length} 个 '
      '| 失败 ${prepared.errors.length} 个');
  if (prepared.errors.isNotEmpty) {
    final first = prepared.errors.entries.first;
    print('  首个失败：${first.key.split('/').last} → ${first.value}');
  }
  print('总键 $totalKeys | 词库预填 $prefilled | 需机翻 $remaining');
  print('');

  // --- 阶段 2：跨 mod 去重合批 + 真实 4-worker 翻译 ---
  final marks = <int>[]; // 每批完成时的累计毫秒
  Map<String, String> sentFlat = {};
  Map<String, String> rawTr = {};
  List<String> rawWarnings = [];
  final sw = Stopwatch()..start();
  final result = await translateBatchJars(
    prepared.ok,
    backend: (flat) async {
      sentFlat = flat;
      final (tr, warnings) = await translateOpenai(
        flat,
        cfg,
        progressCb: (done, total) {
          marks.add(sw.elapsedMilliseconds);
          final step = cfg.maxWorkers * 5;
          if (done % step == 0 || done == total) {
            print('  进度 $done/$total 批 | 累计 ${_sec(sw.elapsedMilliseconds)}s');
          }
        },
      );
      rawTr = tr;
      rawWarnings = warnings;
      return (tr, warnings);
    },
  );
  sw.stop();
  final totalMs = sw.elapsedMilliseconds;
  final batches = marks.length;

  print('');
  print('=== 实测结果 ===');
  print('去重后唯一文本 ${result.uniqueTexts} 条'
      '（原始 $remaining 条，同文案少发 ${result.savedRequests} 条）');
  print('实际请求 $batches 批 × 最多 $batchSize 条 | 总墙钟 ${_sec(totalMs)}s '
      '(${(totalMs / 60000).toStringAsFixed(2)} 分钟)');
  if (batches > 0) {
    print('摊薄每批 ${(totalMs / batches / 1000).toStringAsFixed(2)}s'
        '（4 并发下非单批延迟） | 等效每轮(${cfg.maxWorkers} 批) '
        '${(totalMs / batches * cfg.maxWorkers / 1000).toStringAsFixed(2)}s');
    // 按 4 批一组的完成时刻，反映共享平台是否越跑越慢
    final rounds = <String>[];
    for (var i = cfg.maxWorkers - 1; i < batches; i += cfg.maxWorkers) {
      rounds.add('${(marks[i] / 1000).toStringAsFixed(0)}s');
    }
    final shown = rounds.length <= 12
        ? rounds
        : [...rounds.take(6), '…', ...rounds.skip(rounds.length - 4)];
    print('轮次累计完成时刻：${shown.join(' / ')}');
    final firstRound = marks[(cfg.maxWorkers - 1).clamp(0, batches - 1).toInt()];
    final lastRound = marks[batches - 1] - (batches >= cfg.maxWorkers * 2
        ? marks[batches - 1 - cfg.maxWorkers]
        : 0);
    print('首轮 ${_sec(firstRound)}s | 末轮约 ${_sec(lastRound)}s'
        '（两值接近说明共享平台连续负载下未明显排队）');
  }

  // --- 质量 / 完整性 ---
  final chinese = RegExp(r'[\u4e00-\u9fff]');
  final latin = RegExp(r'[A-Za-z]');
  final unchangedEntries = rawTr.entries
      .where((e) => e.value == sentFlat[e.key])
      .toList();
  final unchanged = unchangedEntries.length;
  final zhCount = rawTr.values.where((v) => chinese.hasMatch(v)).length;
  final srcWithLatin = sentFlat.values.where(latin.hasMatch).length;
  final unchangedLatin = unchangedEntries
      .where((e) => latin.hasMatch(sentFlat[e.key] ?? ''))
      .length;
  var failBatches = 0;
  var missingKeys = 0;
  var placeholder = 0;
  for (final w in rawWarnings) {
    if (w.startsWith('批次调用失败')) {
      failBatches++;
    } else if (w.startsWith('缺少键')) {
      missingKeys++;
    } else {
      placeholder++;
    }
  }
  var distributed = 0;
  var emptyTargets = 0;
  for (final p in prepared.ok) {
    for (final prep in p.preps) {
      final got =
          result.forTarget(p.jarPath, prep.sourceEntry) ??
          const <String, String>{};
      prep.remaining.forEach((k, _) {
        distributed++;
        if ((got[k] ?? '').isEmpty) emptyTargets++;
      });
    }
  }
  print('译文 ${rawTr.length}/${sentFlat.length} 条 | 含中文 $zhCount 条 '
      '| 原样返回 $unchanged 条');
  print('  其中源文本含英文 $srcWithLatin 条，原样未译 $unchangedLatin 条'
      '（真·未译率 ${srcWithLatin == 0 ? '0' : (100 * unchangedLatin / srcWithLatin).toStringAsFixed(1)}%）；'
      '其余 ${unchanged - unchangedLatin} 条为纯数字/符号/占位符，原样返回属正常');
  print('warnings ${rawWarnings.length} 条'
      '（批次失败 $failBatches / 缺键 $missingKeys / 占位符回填 $placeholder）');
  print('译文分发 $distributed 键 | 空译文 $emptyTargets 键');
  if (rawWarnings.isNotEmpty) {
    for (final w in rawWarnings.take(3)) {
      print('  样例警告：$w');
    }
  }

  // --- 速率与外推 ---
  print('');
  print('=== 速率 ===');
  final sec = totalMs / 1000;
  print('机翻键 $remaining 条 / ${sec.toStringAsFixed(1)}s = '
      '${(remaining / sec).toStringAsFixed(1)} 键/秒');
  print('总键 $totalKeys 条 / '
      '${(prepSw.elapsedMilliseconds / 1000 + sec).toStringAsFixed(1)}s = '
      '${(totalKeys / (prepSw.elapsedMilliseconds / 1000 + sec)).toStringAsFixed(1)} 键/秒'
      '（含解析，不含 jar 打包）');
  if (batches > 0) {
    final perBatch = sec / batches;
    const histKeys = 31368;
    const histHit = 19357;
    const histRest = histKeys - histHit;
    // 用本次「唯一文本 / 需机翻」比例外推 11-13 那次批量的请求数
    final ratio = remaining == 0
        ? 1.0
        : result.uniqueTexts / remaining;
    final histBatches = (histRest * ratio / batchSize).ceil();
    final histSec = histBatches * perBatch;
    print('外推 11-13 那次 122 mod / $histKeys 键（需机翻 $histRest）：'
        '约 $histBatches 批 → ${(histSec / 60).toStringAsFixed(1)} 分钟'
        '（历史实测 87.2 分钟，按本次实测秒/批线性外推，仅供参考）');
  }
  print('');
  print('=== 零污染确认 ===');
  print('本探针未写任何 jar / 词库 / 缓存 / stats / mods 文件；'
      '仅调用外部翻译 API。');
}
