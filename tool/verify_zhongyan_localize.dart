// 一次性验证脚本：用真实配置 + 真实 API Key 跑终焉决斗整合包汉化。
// 用法：flutter test tool/verify_zhongyan_localize.dart
// 只在临时复制的工作目录上跑，不碰用户原始数据。
import 'dart:io';

import 'package:mc_localizer_flutter/core/app_config.dart';
import 'package:mc_localizer_flutter/core/backend_factory.dart';
import 'package:mc_localizer_flutter/core/one_click_flow.dart';

void main() async {
  final keyFile = File(
    r'C:/Users/asus/WorkBuddy/2026-11-28-21-40-38/output/verify_zhongyan/.key_tmp',
  );
  final work = r'C:/Users/asus/WorkBuddy/2026-11-28-21-40-38/output/verify_zhongyan/work';
  final key = keyFile.readAsStringSync().trim();

  final cfg = AppConfig(dataDir: r'D:/MC 模组工坊/userdata');
  cfg.backend = BackendKind.openai;
  cfg.engine.apiKey = key;
  cfg.engine.baseUrl = 'https://api.siliconflow.cn/v1';
  cfg.engine.model = 'deepseek-ai/DeepSeek-V4.1-Flash';
  cfg.engine.temperature = 0.3;
  cfg.useBuiltinGlossary = true;
  cfg.useCache = false; // 强制真实调用，不用昨天残留缓存
  cfg.useFuzzy = true;

  stdout.writeln('=== 开始汉化验证 ===');
  stdout.writeln('工作目录: $work');
  stdout.writeln('后端: ${cfg.engine.baseUrl} / ${cfg.engine.model}');

  final sw = Stopwatch()..start();
  final result = await runModpackOneClickLocalize(
    cfg: cfg,
    unpackDir: work,
    gameVersion: '1.20.1',
    onStage: (s) => stdout.writeln('阶段: $s'),
    onProgress: (d, t) {
      if (d % 200 == 0 || d == t) stdout.writeln('Mod进度: $d/$t');
    },
  );
  sw.stop();

  stdout.writeln('=== 结果 ===');
  stdout.writeln('成功: ${result.ok}');
  stdout.writeln('错误: ${result.error}');
  stdout.writeln('Mod数: ${result.modCount}');
  stdout.writeln('新译: ${result.appliedKeys}');
  stdout.writeln('拒绝: ${result.rejectedKeys}');
  stdout.writeln('耗时: ${sw.elapsed.inSeconds}s');
  if (result.warnings.isNotEmpty) {
    stdout.writeln('警告(${result.warnings.length}):');
    for (final w in result.warnings.take(10)) {
      stdout.writeln('  - $w');
    }
  }
  if (result.ok && result.packPath != null) {
    final f = File(result.packPath!);
    stdout.writeln('产物: ${f.path} (${f.lengthSync()} B)');
  }
}
