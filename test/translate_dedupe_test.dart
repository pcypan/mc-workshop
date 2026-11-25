// 同文案去重：工具函数 + 缓存包装器的实际请求量。
import 'dart:io';

import 'package:mc_localizer_flutter/core/backend_factory.dart';
import 'package:mc_localizer_flutter/core/engines.dart';
import 'package:mc_localizer_flutter/core/openai_translate.dart'
    hide ProgressCallback;
import 'package:mc_localizer_flutter/core/translate_dedupe.dart';
import 'package:test/test.dart';

class _FakeEngine extends TranslateEngine {
  int calls = 0;
  Map<String, String> lastInput = {};

  @override
  TranslateEngineKind get kind => TranslateEngineKind.myMemory;
  @override
  String get name => 'Fake';
  @override
  bool get isConfigured => true;
  @override
  String get configHint => 'fake engine for dedupe test';

  @override
  Future<(Map<String, String>, List<String>)> translate(
    Map<String, String> flat, {
    ProgressCallback? progressCb,
  }) async {
    calls++;
    lastInput = Map.of(flat);
    progressCb?.call(flat.length, flat.length);
    return (
      {for (final e in flat.entries) e.key: '译-${e.value}'},
      <String>[],
    );
  }
}

void main() {
  test('按源文本去重，代表键沿用真实键名', () {
    final d = dedupeBySource({
      'gui.yes': 'Yes',
      'gui.no': 'No',
      'button.ok': 'Yes',
      'config.enabled': 'Enabled',
    });
    expect(d.uniqueCount, 3);
    expect(d.originalCount, 4);
    expect(d.savedRequests, 1);
    expect(d.flat['gui.yes'], 'Yes');
    expect(d.groups['gui.yes'], ['gui.yes', 'button.ok']);
    expect(d.flat.containsKey('button.ok'), isFalse);
  });

  test('空文本也合并成一组，不会重复请求', () {
    final d = dedupeBySource({'a': '', 'b': '', 'c': 'Stone'});
    expect(d.uniqueCount, 2);
    expect(d.groups['a'], ['a', 'b']);
  });

  test('展开译文回填所有重复键，漏返的代表键保留原文', () {
    final d = dedupeBySource({
      'a': 'Yes',
      'b': 'No',
      'c': 'Yes',
      'd': 'Enabled',
    });
    final expanded = expandDedupedTranslations({
      'a': '是',
      // 故意漏返 No / Enabled 的代表键
    }, d);
    expect(expanded['a'], '是');
    expect(expanded['c'], '是');
    expect(expanded['b'], 'No', reason: '漏返时保留原文，与引擎失败回填一致');
    expect(expanded['d'], 'Enabled');
    expect(expanded.length, 4);
  });

  test('cachedEngineTranslate 对重复文案只发一次请求', () async {
    final tmp = Directory.systemTemp.createTempSync('dedupe_cache_test');
    addTearDown(() {
      try {
        tmp.deleteSync(recursive: true);
      } catch (_) {}
    });
    final cache = TranslateCache('${tmp.path}${Platform.pathSeparator}c.json');
    final engine = _FakeEngine();
    final flat = {
      'a': 'Yes',
      'b': 'Diamond',
      'c': 'Yes',
      'd': 'Diamond',
      'e': 'Yes',
    };
    final (tr, warns) = await cachedEngineTranslate(flat, engine, cache);
    expect(warns, isEmpty);
    expect(engine.calls, 1);
    expect(engine.lastInput.length, 2);
    expect(tr['a'], '译-Yes');
    expect(tr['c'], '译-Yes');
    expect(tr['e'], '译-Yes');
    expect(tr['b'], '译-Diamond');
    expect(tr['d'], '译-Diamond');
    expect(cache.get('Yes'), '译-Yes');
    expect(cache.get('Diamond'), '译-Diamond');
  });

  test('去重不影响「失败回填原文不写缓存」铁律', () async {
    final tmp = Directory.systemTemp.createTempSync('dedupe_fail_test');
    addTearDown(() {
      try {
        tmp.deleteSync(recursive: true);
      } catch (_) {}
    });
    final cache = TranslateCache('${tmp.path}${Platform.pathSeparator}c.json');
    final engine = _FakeEngine();
    // 模拟引擎失败：译文与原文相同
    final (tr, _) = await cachedEngineTranslate(
      {'a': 'Stone', 'b': 'Stone'},
      _FailEngine(),
      cache,
    );
    expect(tr['a'], 'Stone');
    expect(tr['b'], 'Stone');
    expect(cache.get('Stone'), isNull);
    expect(engine.calls, 0);
  });
}

class _FailEngine extends TranslateEngine {
  @override
  TranslateEngineKind get kind => TranslateEngineKind.myMemory;
  @override
  String get name => 'Fail';
  @override
  bool get isConfigured => true;
  @override
  String get configHint => 'always fails';

  @override
  Future<(Map<String, String>, List<String>)> translate(
    Map<String, String> flat, {
    ProgressCallback? progressCb,
  }) async {
    progressCb?.call(flat.length, flat.length);
    return ({for (final e in flat.entries) e.key: e.value}, <String>[]);
  }
}
