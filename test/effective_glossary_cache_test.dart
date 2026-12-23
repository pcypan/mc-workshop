// 生效词库缓存：词库未变时必须复用同一实例（否则每次访问都重新合并 46 万条
// 内置词并重建模糊索引，主 isolate 会卡近 2 秒）；用户改动后必须立刻失效。
import 'package:mc_localizer_flutter/core/app_config.dart';
import 'package:mc_localizer_flutter/core/builtin_glossary.dart'
    show builtinGlossary;
import 'package:test/test.dart';

void main() {
  test('effectiveGlossary 缓存命中，且内容变化后立即失效', () {
    final cfg = AppConfig(dataDir: '/tmp/effective_glossary_cache_test')
      ..useBuiltinGlossary = true
      ..glossary = {'Stone': '石头'};

    final a = cfg.effectiveGlossary;
    final b = cfg.effectiveGlossary;
    expect(identical(a, b), isTrue, reason: '词库未变应复用同一合并实例');
    expect(a['Stone'], '石头');

    // 同长度改值：指纹必须能发现，不能继续用旧译名。
    cfg.glossary['Stone'] = '石';
    final c = cfg.effectiveGlossary;
    expect(identical(a, c), isFalse);
    expect(c['Stone'], '石');

    // 新增词条。
    cfg.glossary['Copper'] = '铜';
    expect(cfg.effectiveGlossary['Copper'], '铜');

    // 忽略内置词条：只影响内置层，用户词库同键仍然生效。
    final builtinKey = builtinGlossary.keys.first;
    expect(cfg.effectiveGlossary.containsKey(builtinKey), isTrue);
    cfg.glossaryIgnore.add(builtinKey);
    final d = cfg.effectiveGlossary;
    expect(d.containsKey(builtinKey), isFalse);
    expect(d['Copper'], '铜');
    expect(d['Stone'], '石', reason: '用户词条不受忽略列表影响');

    // 关闭内置词库时直接返回用户词库本体。
    cfg.useBuiltinGlossary = false;
    expect(identical(cfg.effectiveGlossary, cfg.glossary), isTrue);
  });

  test('后台预热后在主线程直接命中缓存；词库改动后异步路径重新合并', () async {
    final cfg = AppConfig(dataDir: '/tmp/effective_glossary_cache_test')
      ..useBuiltinGlossary = true
      ..glossary = {'Stone': '石头'};

    cfg.prewarmEffectiveGlossary();
    final a = await cfg.effectiveGlossaryAsync();
    expect(a['Stone'], '石头');
    // 预热结果写进了同步缓存：同步访问拿到的是同一个实例，不会再合并一次。
    expect(identical(cfg.effectiveGlossary, a), isTrue);

    // 预热完成后再改词库：缓存失效，异步路径必须给出新译名。
    cfg.glossary['Stone'] = '石';
    final b = await cfg.effectiveGlossaryAsync();
    expect(identical(a, b), isFalse);
    expect(b['Stone'], '石');
    expect(identical(cfg.effectiveGlossary, b), isTrue);
  });
}