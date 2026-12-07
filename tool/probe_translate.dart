// 只用来看「免费聚合后端」在本机到底能不能翻：给 3 条英文，打印译文与耗时。
import 'package:mc_localizer_flutter/core/app_config.dart';
import 'package:mc_localizer_flutter/core/backend_factory.dart';

Future<void> main(List<String> args) async {
  final dataDir = args.isNotEmpty ? args[0] : r'D:\MC 模组工坊\userdata_e2e';
  final cfg = AppConfig.loadFrom(dataDir);
  print('backend=${cfg.backend.name} cache=${cfg.cachePath}');
  final engine = buildEngine(cfg.backend, cfg.engine);
  print('engine=${engine.name} configured=${engine.isConfigured}');
  final sw = Stopwatch()..start();
  final (out, warnings) = await engine.translate({
    'a': 'Shrapnel Shell',
    'b': 'Right click to add to storage',
    'c': 'Cooldown: %s seconds',
  });
  sw.stop();
  print('耗时 ${sw.elapsedMilliseconds} ms');
  out.forEach((k, v) => print('$k => $v'));
  print('warnings=$warnings');
}
