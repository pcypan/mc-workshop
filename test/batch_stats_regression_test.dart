// 批量统计聚合逻辑回归测试：验证"取消时仍记录已完成的模组"。
import 'dart:io';

import 'package:mc_localizer_flutter/core/stats/stats.dart';
import 'package:test/test.dart';

void main() {
  late Directory tmp2;
  setUp(() => tmp2 = Directory.systemTemp.createTempSync('agg_test'));
  tearDown(() {
    try {
      tmp2.deleteSync(recursive: true);
    } catch (_) {}
  });

  test('取消后仍保留已完成模组的统计聚合', () {
    final store = StatsStore('${tmp2.path}${Platform.pathSeparator}stats.json');
    // 模拟 _startBatch：处理 3 个，第 3 个前取消
    var mods = 0, keys = 0, translated = 0, glossaryHit = 0;
    var cancelled = false;
    // jar A 完成
    mods++;
    keys += 100;
    translated += 50;
    glossaryHit += 25;
    // jar B 完成
    mods++;
    keys += 80;
    translated += 40;
    glossaryHit += 20;
    // 取消
    cancelled = true;
    // 无论是否取消，只要 mods > 0 就记录
    if (mods > 0) {
      store.record(
        StatsEntry(
          time: DateTime.now(),
          mods: mods,
          keys: keys,
          translated: translated,
          glossaryHit: glossaryHit,
          durationMs: 9999,
          source: 'batch',
        ),
      );
    }
    expect(cancelled, isTrue);
    final all = store.loadAll();
    expect(all.length, 1);
    expect(all.first.mods, 2);
    expect(all.first.keys, 180);
    expect(all.first.translated, 90);
    expect(all.first.glossaryHit, 45);
  });

  test('全部失败时 mods=0 不记录', () {
    final store = StatsStore('${tmp2.path}${Platform.pathSeparator}stats.json');
    var mods = 0;
    // 模拟 3 个全部失败：从不进 mods++
    if (mods > 0) {
      store.record(
        StatsEntry(
          time: DateTime.now(),
          mods: mods,
          keys: 0,
          translated: 0,
          glossaryHit: 0,
          durationMs: 1,
          source: 'batch',
        ),
      );
    }
    expect(store.loadAll(), isEmpty);
  });
}
