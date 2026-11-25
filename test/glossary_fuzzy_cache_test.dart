// 模糊索引缓存的回归测试。
//
// 背景：批量汉化时每个 jar 都调 applyGlossaryFuzzy，索引构建 ~190ms/次。
// 缓存按「词库实例 identity + 参数」复用索引，避免 20 jar × 190ms 主线程冻结。
// 本测试锁住缓存正确性：复用不能串味，词库换实例/参数变化必须立即生效。
import 'package:flutter_test/flutter_test.dart';

import 'package:mc_localizer_flutter/core/glossary.dart';

void main() {
  group('模糊索引缓存正确性', () {
    test('同一词库实例、相同参数 → 结果一致', () {
      final g = {'Blast Furnace': '高炉', 'Iron Ingot': '铁锭'};
      final flat = {'k1': 'Smelt Iron Ingot in Blast Furnace'};

      final (p1, r1, _) = applyGlossaryFuzzy(flat, g);
      final (p2, r2, _) = applyGlossaryFuzzy(flat, g);

      expect(p1, equals(p2));
      expect(r1, equals(r2));
    });

    test('词库换实例（用户改词库） → 新译名立即生效，不命中旧缓存', () {
      final g1 = {'Blast Furnace': '高炉'};
      final g2 = {'Blast Furnace': '熔炉'}; // 新实例，用户改了译名
      final flat = {'k1': 'Blast Furnace'};

      final (p1, _) = _prefill(flat, g1);
      expect(p1['k1'], '高炉');

      final (p2, _) = _prefill(flat, g2);
      expect(p2['k1'], '熔炉');
    });

    test('minLen 参数变化 → 不串用另一参数的索引', () {
      final g = {'A': '甲', 'Blast Furnace': '高炉'};
      final flat = {'k1': 'Blast Furnace'};

      // 先把 minLen=3 的索引塞进缓存
      applyGlossaryFuzzy(flat, g, minLen: 3);
      // 再以 minLen=10 调用：'Blast Furnace' 长于 10，仍应命中
      final (p, r, _) = applyGlossaryFuzzy(flat, g, minLen: 10);
      expect(p['k1'], '高炉');
      expect(r, isEmpty);
    });

    test('空词库不进入缓存路径，行为与原来一致', () {
      final flat = {'k1': 'Some English Text'};
      final (p, r, _) = applyGlossaryFuzzy(flat, const {});
      expect(p, isEmpty);
      expect(r, equals(flat));
    });
  });
}

(Map<String, String>, Map<String, String>) _prefill(
  Map<String, String> flat,
  Map<String, String> g,
) {
  final (p, r, _) = applyGlossaryFuzzy(flat, g);
  return (p, r);
}
