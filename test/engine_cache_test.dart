// 通用翻译缓存（非 OpenAI 引擎）测试：豆包第三次复测「免费后端缓存缺失」。
import 'dart:io';

import 'package:mc_localizer_flutter/core/backend_factory.dart';
import 'package:mc_localizer_flutter/core/engines.dart';
import 'package:mc_localizer_flutter/core/openai_translate.dart'
    hide ProgressCallback;
import 'package:test/test.dart';

class _FakeEngine extends TranslateEngine {
  int calls = 0;
  Map<String, String> lastInput = {};
  bool failBackOriginal = false;

  @override
  TranslateEngineKind get kind => TranslateEngineKind.myMemory;
  @override
  String get name => 'Fake';
  @override
  bool get isConfigured => true;
  @override
  String get configHint => 'fake engine for test';

  @override
  Future<(Map<String, String>, List<String>)> translate(
    Map<String, String> flat, {
    ProgressCallback? progressCb,
  }) async {
    calls++;
    lastInput = Map.of(flat);
    progressCb?.call(flat.length, flat.length);
    final tr = <String, String>{
      for (final e in flat.entries)
        e.key: failBackOriginal ? e.value : '译-${e.value}',
    };
    return (tr, <String>[]);
  }
}

void main() {
  late Directory tmp;
  late TranslateCache cache;
  late _FakeEngine engine;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('engine_cache_test');
    cache = TranslateCache('${tmp.path}${Platform.pathSeparator}cache.json');
    engine = _FakeEngine();
  });
  tearDown(() {
    try {
      tmp.deleteSync(recursive: true);
    } catch (_) {}
  });

  const flat = {
    'k1': 'Iron Ingot',
    'k2': 'Diamond',
    'k3': 'Diamond', // 同文案两个键
  };

  test('命中的键不传给引擎，未命中译完回填缓存', () async {
    cache.put('Iron Ingot', '铁锭');
    final (tr, warns) = await cachedEngineTranslate(flat, engine, cache);
    expect(warns, isEmpty);
    expect(tr['k1'], '铁锭');
    expect(tr['k2'], '译-Diamond');
    expect(tr['k3'], '译-Diamond');
    expect(engine.calls, 1);
    expect(engine.lastInput.containsKey('k1'), isFalse);
    // 同文案去重后 k2/k3 合并成 1 次请求，译文展开回填到两个键。
    expect(engine.lastInput.length, 1);
    expect(tr['k3'], '译-Diamond');
    expect(cache.get('Diamond'), '译-Diamond');
  });

  test('第二次相同文本全命中，不再调用引擎且进度走满', () async {
    await cachedEngineTranslate(flat, engine, cache); // 预热
    final before = engine.calls;
    var lastDone = 0;
    var lastTotal = 0;
    final (tr, _) = await cachedEngineTranslate(
      flat,
      engine,
      cache,
      progressCb: (done, total) {
        lastDone = done;
        lastTotal = total;
      },
    );
    expect(engine.calls, before);
    expect(tr['k2'], '译-Diamond');
    expect(lastDone, flat.length);
    expect(lastTotal, flat.length);
  });

  test('引擎失败回填原文时不写进缓存，下次仍会重试', () async {
    engine.failBackOriginal = true;
    final (tr, _) = await cachedEngineTranslate({'a': 'Stone'}, engine, cache);
    expect(tr['a'], 'Stone');
    expect(cache.get('Stone'), isNull);
    // 恢复成功后才入缓存
    engine.failBackOriginal = false;
    final (tr2, _) = await cachedEngineTranslate({'a': 'Stone'}, engine, cache);
    expect(tr2['a'], '译-Stone');
    expect(cache.get('Stone'), '译-Stone');
  });

  test('engineToBackend：useCache=false 时绕过缓存全量请求', () async {
    cache.put('Iron Ingot', '铁锭');
    final backend = engineToBackend(
      engine,
      EngineConfig(),
      cache: cache,
      useCache: false,
    );
    final (tr, _) = await backend(flat);
    expect(engine.calls, 1);
    expect(engine.lastInput.length, 3);
    expect(tr['k1'], '译-Iron Ingot');
  });

  test('engineToBackend：useCache=true 时免费引擎也命中缓存', () async {
    cache.put('Iron Ingot', '铁锭');
    cache.put('Diamond', '钻石');
    final backend = engineToBackend(
      engine,
      EngineConfig(),
      cache: cache,
      useCache: true,
    );
    final (tr, _) = await backend(flat);
    expect(engine.calls, 0);
    expect(tr['k1'], '铁锭');
    expect(tr['k2'], '钻石');
    expect(tr['k3'], '钻石');
  });
}
