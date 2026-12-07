import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/launcher/selfcontained_modpack.dart';

void main() {
  group('StageAggregator', () {
    late List<(String, int, int)> events;

    StageAggregator build() {
      events = [];
      return StageAggregator(
        (stage, done, total, msg) => events.add((stage, done, total)),
        '游戏本体',
      );
    }

    test('单个子阶段按比例折算到外层（0–100）', () {
      final agg = build();
      agg.feed('资源文件', 30, 120, '资源文件 30/120');
      expect(events.last.$1, '游戏本体');
      expect(events.last.$3, 100);
      expect(events.last.$2, 25);
    });

    test('多个子阶段取平均，内层条目各自独立', () {
      final agg = build();
      agg.feed('客户端', 1, 1, '客户端');
      agg.feed('资源文件', 0, 100, '资源文件');
      // (100% + 0%) / 2 = 50%
      expect(events.last.$2, 50);
      agg.feed('资源文件', 50, 100, '资源文件');
      // (100% + 50%) / 2 = 75%
      expect(events.last.$2, 75);
    });

    test('同一子阶段更新只覆盖，不增加分母', () {
      final agg = build();
      agg.feed('资源文件', 10, 100, 'a');
      agg.feed('资源文件', 90, 100, 'b');
      expect(events.last.$2, 90);
    });

    test('total 为 0 时按 0 处理，不出现除零', () {
      final agg = build();
      agg.feed('准备', 0, 0, '准备中');
      expect(events.last.$2, 0);
    });

    test('complete 直接推到 100/100 并带文案', () {
      final agg = build();
      agg.feed('客户端', 0, 1, '下载中');
      agg.complete('原版 1.20.1 就绪');
      expect(events.last.$2, 100);
      expect(events.last.$3, 100);
    });
  });
}
