import 'dart:convert';
import 'dart:io';

import 'package:mc_localizer_flutter/core/stats/stats.dart';
import 'package:test/test.dart';

void main() {
  late Directory tmp;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('stats_test');
  });

  tearDown(() {
    try {
      tmp.deleteSync(recursive: true);
    } catch (_) {}
  });

  String statsPath() => '${tmp.path}${Platform.pathSeparator}stats.json';

  test('追加记录并持久化', () {
    final store = StatsStore(statsPath());
    store.record(
      StatsEntry(
        time: DateTime(2026, 11, 11, 9, 0),
        mods: 2,
        keys: 100,
        translated: 60,
        glossaryHit: 40,
        durationMs: 5000,
        source: 'batch',
      ),
    );
    store.record(
      StatsEntry(
        time: DateTime(2026, 11, 11, 10, 0),
        mods: 1,
        keys: 30,
        translated: 20,
        glossaryHit: 10,
        durationMs: 2000,
        source: 'single',
        detail: 'test.jar',
      ),
    );
    // 新文件应存在
    expect(File(statsPath()).existsSync(), isTrue);
    final all = store.loadAll();
    expect(all.length, 2);
    // 新的在前
    expect(all.first.time, DateTime(2026, 11, 11, 10, 0));
    expect(all.first.source, 'single');
    expect(all.first.detail, 'test.jar');
    expect(all.last.mods, 2);
  });

  test('读取损坏文件返回空而非崩溃', () {
    File(statsPath()).writeAsStringSync('{not valid json!!');
    final store = StatsStore(statsPath());
    expect(store.loadAll(), isEmpty);
  });

  test('读取空文件返回空', () {
    File(statsPath()).writeAsStringSync('');
    final store = StatsStore(statsPath());
    expect(store.loadAll(), isEmpty);
  });

  test('无文件返回空', () {
    final store = StatsStore(statsPath());
    expect(store.loadAll(), isEmpty);
  });

  test('清空后返回空', () {
    final store = StatsStore(statsPath());
    store.record(
      StatsEntry(
        time: DateTime(2026, 11, 11),
        mods: 1,
        keys: 1,
        translated: 1,
        glossaryHit: 0,
        durationMs: 1,
        source: 'single',
      ),
    );
    store.clear();
    expect(store.loadAll(), isEmpty);
  });

  test('超过 500 条只保留最新 500 条', () {
    final store = StatsStore(statsPath());
    for (var i = 0; i < 520; i++) {
      store.record(
        StatsEntry(
          time: DateTime(2026, 1, 1).add(Duration(minutes: i)),
          mods: 1,
          keys: 1,
          translated: 1,
          glossaryHit: 0,
          durationMs: 1,
          source: 'single',
        ),
      );
    }
    final all = store.loadAll();
    expect(all.length, 500);
    // 最新的是第 519 分钟
    expect(
      all.first.time,
      DateTime(2026, 1, 1).add(const Duration(minutes: 519)),
    );
  });

  test('序列化与反序列化往返一致', () {
    final e = StatsEntry(
      time: DateTime(2026, 11, 11, 12, 30, 45),
      mods: 3,
      keys: 500,
      translated: 300,
      glossaryHit: 200,
      durationMs: 120000,
      source: 'download',
      detail: 'some-mod',
    );
    final decoded = StatsEntry.fromJson(e.toJson());
    expect(decoded.time, e.time);
    expect(decoded.mods, e.mods);
    expect(decoded.keys, e.keys);
    expect(decoded.translated, e.translated);
    expect(decoded.glossaryHit, e.glossaryHit);
    expect(decoded.durationMs, e.durationMs);
    expect(decoded.source, e.source);
    expect(decoded.detail, e.detail);
  });

  test('jsonEncode 顶层是数组（兼容旧结构）', () {
    final store = StatsStore(statsPath());
    store.record(
      StatsEntry(
        time: DateTime(2026, 11, 11),
        mods: 1,
        keys: 1,
        translated: 1,
        glossaryHit: 0,
        durationMs: 1,
        source: 'single',
      ),
    );
    final raw = jsonDecode(File(statsPath()).readAsStringSync());
    expect(raw, isA<List>());
  });
}
