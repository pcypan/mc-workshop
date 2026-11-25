/// 回归：免费引擎冷启动响应慢于 3 秒时不应被连通性探测误判为不可用。
///
/// 实测：MyMemory 首次请求 7s（DNS/连接冷启动），后续 1~2s；原探测窗口 3s
/// 直接把可用引擎跳过，叠加 Google 端点不可达就变成「全部免费引擎均不可用」。
library;

import 'package:test/test.dart';

import 'package:mc_localizer_flutter/core/engines.dart';

/// 模拟冷启动慢响应：4 秒（> 旧 3s 窗口，< 新 10s 窗口）。
class _SlowEngine extends TranslateEngine {
  @override
  TranslateEngineKind get kind => TranslateEngineKind.myMemory;

  @override
  String get name => '慢速测试引擎';

  @override
  bool get isConfigured => true;

  @override
  String get configHint => '';

  @override
  Future<(Map<String, String>, List<String>)> translate(
    Map<String, String> flat, {
    ProgressCallback? progressCb,
  }) async {
    await Future<void>.delayed(const Duration(seconds: 4));
    progressCb?.call(flat.length, flat.length);
    return (
      {for (final k in flat.keys) k: '铁锭'},
      <String>[],
    );
  }
}

void main() {
  test('冷启动 4 秒的可用免费引擎不应被探测跳过', () async {
    final engine = FreeOnlineEngine(
      EngineConfig(),
      engineFactory: () => [_SlowEngine()],
    );
    final (tr, warnings) = await engine.translate({'a': 'Iron Ingot'});

    expect(tr['a'], '铁锭', reason: '可用引擎慢启动也应参与翻译，而不是保留原文');
    expect(
      warnings.any((w) => w.contains('[跳过]')),
      isFalse,
      reason: '慢启动不应被误判为不可用',
    );
  });
}
