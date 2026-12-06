// 一次性探针：验证 Google 引擎的「连续不可达熔断」是否生效。
// 国内网络直连 translate.googleapis.com 会超时；期望前 3 条各等约 10s，
// 之后剩余条目立即失败（不再逐条等超时），且 warnings 给出熔断说明。
import 'package:mc_localizer_flutter/core/engines.dart';

Future<void> main() async {
  final cfg = EngineConfig();
  final engine = GoogleEngine(cfg);
  final flat = {
    for (var i = 0; i < 8; i++) 'k$i': 'Probe Sentence Number $i',
  };
  final sw = Stopwatch()..start();
  final (tr, warnings) = await engine.translate(flat);
  sw.stop();
  print('耗时=${sw.elapsedMilliseconds}ms');
  print('返回条目=${tr.length} 全部仍是原文=${tr.values.every((v) => v.startsWith('Probe'))}');
  for (final w in warnings) {
    print('WARN: $w');
  }
}
