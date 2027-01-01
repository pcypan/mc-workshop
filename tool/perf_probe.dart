// ignore_for_file: avoid_print
// 性能改造探针（只读真实 mod jar，不写 mods 目录、不调用外部翻译 API）：
//   A. 真实 jar 跨 mod 合批 + 同文案去重，量化请求数下降；
//   B. worker 消费队列 vs 旧批次栅栏，在「慢请求分散」场景下的耗时对比；
//   C. 本地 mock OpenAI 服务，验证真 worker 池在真实 HTTP 链路上正确收齐译文。
// 运行：dart run tool/perf_probe.dart
import 'dart:convert';
import 'dart:io';

import 'package:mc_localizer_flutter/core/batch_localizer.dart';
import 'package:mc_localizer_flutter/core/batch_workers.dart';
import 'package:mc_localizer_flutter/core/jar_utils.dart';
import 'package:mc_localizer_flutter/core/openai_translate.dart';

const String _versionsDir =
    'D:/PCL2/蛊真人/电脑端 蛊真人 1.21.1(服务器+懒人包+解压既玩)'
    '/.minecraft/versions';
const List<String> _modsDirs = [
  '$_versionsDir/等价无尽机械 - PeojectE Avaritia Create/mods',
  '$_versionsDir/DeceasedCraft - Urban Zombie Apocalypse/mods',
];

Future<void> main() async {
  await _probeBatchMerge();
  await _probeWorkerPool();
  await _probeTranslateOpenaiHttp();
}

Future<void> _probeBatchMerge() async {
  print('=== A. 真实 mod jar 合批 / 去重收益 ===');
  // 大量 mod 是纯库、不含语言文件；先筛出确实能汉化的 jar 再做对比。
  final jars = <String>[];
  for (final d in _modsDirs) {
    final dir = Directory(d);
    if (!dir.existsSync()) continue;
    for (final f in dir.listSync().whereType<File>()) {
      if (jars.length >= 24) break;
      if (!f.path.endsWith('.jar') || f.path.endsWith('_zh_cn.jar')) continue;
      try {
        if (findLangFiles(f.path).isNotEmpty) jars.add(f.path);
      } catch (_) {
        // 损坏的 jar 直接跳过
      }
    }
    if (jars.length >= 24) break;
  }
  if (jars.isEmpty) {
    print('未找到含语言文件的样本 jar，跳过');
    return;
  }
  print('样本：${jars.length} 个含语言文件的真实 jar');

  final appData = Platform.environment['APPDATA'] ?? '';
  final glossaryPath =
      '$appData/com.example/mc_localizer_flutter/glossary.json';
  Map<String, String> glossary = const {};
  if (File(glossaryPath).existsSync()) {
    final raw = jsonDecode(File(glossaryPath).readAsStringSync()) as Map;
    glossary = {
      for (final e in raw.entries)
        e.key.toString(): e.value.toString(),
    };
  }

  Future<void> report(String label, Map<String, String> g) async {
    final prepared = await prepareBatchJars(jars, glossary: g);
    if (prepared.errors.isNotEmpty) {
      final first = prepared.errors.entries.first;
      print('  首个解析失败样例：${first.key.split('/').last} → ${first.value}');
    }
    var totalKeys = 0;
    var prefilled = 0;
    var remaining = 0;
    var oldBatches = 0;
    for (final p in prepared.ok) {
      totalKeys += p.prep.baseFlat.length;
      prefilled += p.prep.prefilled.length;
      remaining += p.prep.remaining.length;
      // 旧流程：逐 mod 串行，每个 mod 自己的 remaining 单独按 40 分批
      oldBatches += (p.prep.remaining.length / batchSize).ceil();
    }
    var wrong = 0;
    var checked = 0;
    final tr = await translateBatchJars(
      prepared.ok,
      backend: (flat) async => (
        {for (final e in flat.entries) e.key: '译-${e.value}'},
        <String>[],
      ),
    );
    for (final p in prepared.ok) {
      final got =
          tr.forTarget(p.jarPath, p.prep.sourceEntry) ?? <String, String>{};
      p.prep.remaining.forEach((k, en) {
        checked++;
        if (got[k] != '译-$en') wrong++;
      });
    }
    final newBatches = (tr.uniqueTexts / batchSize).ceil();
    final saved = oldBatches == 0
        ? 0.0
        : 100.0 * (oldBatches - newBatches) / oldBatches;
    print(
      '$label：${prepared.ok.length} 个 jar（解析失败 ${prepared.errors.length}）'
      ' / 总键 $totalKeys / 词库预填 $prefilled / 需机翻 $remaining',
    );
    print(
      '  旧（逐 mod 分批）：$oldBatches 批；'
      '新（跨 mod 合批+去重）：${tr.uniqueTexts} 条唯一文本 → $newBatches 批；'
      '同文案少发 ${tr.savedRequests} 条；请求数减少 ${saved.toStringAsFixed(1)}%',
    );
    print('  译文分发校验：$checked 键，错发 $wrong 键');
  }

  await report('当前词库（${glossary.length} 条）', glossary);
  await report('空词库（模拟首次翻译）', const {});
}

Future<void> _probeWorkerPool() async {
  print('');
  print('=== B. worker 消费队列 vs 旧批次栅栏 ===');
  const workers = 4;
  final batches = List.generate(20, (i) => i);
  const slow = {0, 5, 10, 15};
  Future<void> call(int i) => Future<void>.delayed(
    Duration(milliseconds: slow.contains(i) ? 450 : 20),
  );

  final swPool = Stopwatch()..start();
  await runBatchWorkers<int>(batches, workers, call);
  swPool.stop();

  final swBarrier = Stopwatch()..start();
  final futures = <Future<void>>[];
  for (final b in batches) {
    futures.add(call(b));
    if (futures.length >= workers) {
      await Future.wait(futures);
      futures.clear();
    }
  }
  if (futures.isNotEmpty) await Future.wait(futures);
  swBarrier.stop();

  final ratio = swBarrier.elapsedMilliseconds / swPool.elapsedMilliseconds;
  print(
    '20 批 / 4 并发 / 4 个慢批（450ms）分散在第 0、5、10、15 批：',
  );
  print(
    '  栅栏：${swBarrier.elapsedMilliseconds} ms；'
    'worker 池：${swPool.elapsedMilliseconds} ms；'
    '加速 ${ratio.toStringAsFixed(2)}x',
  );
}

Future<void> _probeTranslateOpenaiHttp() async {
  print('');
  print('=== C. translateOpenai 真 HTTP 链路（本地 mock 服务）===');
  var reqCount = 0;
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  server.listen((req) async {
    final idx = reqCount++;
    final body = await utf8.decoder.bind(req).join();
    final decoded = jsonDecode(body) as Map<String, dynamic>;
    final messages = decoded['messages'] as List;
    final userMsg = (messages[1] as Map)['content'].toString();
    final subset =
        jsonDecode(userMsg.substring(userMsg.indexOf('{'))) as Map;
    await Future<void>.delayed(
      Duration(milliseconds: idx == 0 ? 300 : 15),
    );
    final content = jsonEncode({
      for (final k in subset.keys) k.toString(): '译-${subset[k]}',
    });
    req.response.headers.contentType = ContentType.json;
    req.response.write(jsonEncode({
      'choices': [
        {
          'message': {'content': content},
        },
      ],
    }));
    await req.response.close();
  });

  final flat = <String, String>{
    for (var i = 0; i < 120; i++) 'key.$i': 'Text $i',
  };
  final cfg = OpenAiConfig(
    apiKey: 'probe',
    baseUrl: 'http://127.0.0.1:${server.port}/v1',
    maxWorkers: 3,
    timeoutSeconds: 15,
  );
  var lastDone = 0;
  var lastTotal = 0;
  final sw = Stopwatch()..start();
  final (tr, warnings) = await translateOpenai(
    flat,
    cfg,
    progressCb: (done, total) {
      lastDone = done;
      lastTotal = total;
    },
  );
  sw.stop();
  await server.close(force: true);

  final expectedBatches = (flat.length / batchSize).ceil();
  print(
    '${flat.length} 条 / $expectedBatches 批 / 3 worker / 首个请求慢 300ms：'
    '耗时 ${sw.elapsedMilliseconds} ms',
  );
  print(
    '译文 ${tr.length}/${flat.length} 条，warnings ${warnings.length} 条，'
    '进度 $lastDone/$lastTotal，样例 ${tr['key.0']} / ${tr['key.119']}',
  );
  final ok = tr.length == flat.length &&
      warnings.isEmpty &&
      lastDone == lastTotal &&
      lastTotal == expectedBatches &&
      tr['key.0'] == '译-Text 0';
  print(ok ? '结论：通过' : '结论：失败');
  if (!ok) exitCode = 1;
}
