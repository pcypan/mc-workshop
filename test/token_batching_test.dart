/// Token-aware 分批测试：普通短词条保持旧行为、长文本提前切批、
/// 单条超限独占一批、无遗漏无重复、估算口径合理。
library;

import 'package:mc_localizer_flutter/core/token_batching.dart';
import 'package:test/test.dart';

void main() {
  group('estimateTextTokens', () {
    test('空串为 0，单字符至少 1', () {
      expect(estimateTextTokens(''), 0);
      expect(estimateTextTokens('a'), 1);
      expect(estimateTextTokens('中'), 1);
    });

    test('英文约 4 字符 1 token，中文按 1 字符 1 token（更保守）', () {
      final en = estimateTextTokens('Crafting Table'); // 14 字符 ≈ 4 token
      final zh = estimateTextTokens('工作台'); // 3 字 = 3 token
      expect(en, inInclusiveRange(3, 5));
      expect(zh, 3);
      expect(estimateTextTokens('Iron Ingot'), greaterThan(estimateTextTokens('铁锭')));
    });

    test('长文本 token 随长度单调增长', () {
      expect(
        estimateTextTokens('a' * 400),
        greaterThan(estimateTextTokens('a' * 40)),
      );
    });
  });

  group('splitTokenBatches', () {
    test('空 Map 返回空列表', () {
      expect(splitTokenBatches(const {}), isEmpty);
    });

    test('普通短词条仍是每批最多 40 条（兼容旧行为）', () {
      final flat = {
        for (var i = 0; i < 100; i++) 'key.$i': 'Short Item $i',
      };
      final batches = splitTokenBatches(flat);
      expect(batches.length, 3); // 40 + 40 + 20
      expect(batches.map((b) => b.length), [40, 40, 20]);
    });

    test('长文本会提前切批，且每批 token 不超预算', () {
      final long = 'A long paragraph of lore text. ' * 60; // 约 1800 字符
      final flat = <String, String>{
        for (var i = 0; i < 20; i++) 'lore.$i': long,
      };
      const budget = 1000;
      final batches = splitTokenBatches(flat, maxTokensPerBatch: budget);
      expect(batches.length, greaterThan(1));
      for (final batch in batches) {
        final tokens = batch.fold<int>(
          0,
          (sum, k) => sum + estimateEntryTokens(k, flat[k]!),
        );
        // 单条自身可能就超预算（独占一批），否则每批不得超预算。
        final singleOver =
            batch.length == 1 && estimateEntryTokens(batch.first, flat[batch.first]!) > budget;
        expect(singleOver || tokens <= budget, isTrue,
            reason: '批次 token=$tokens 超出预算 $budget');
      }
    });

    test('单条自身超预算时独占一批，不拖累普通词条', () {
      const budget = 100;
      final flat = <String, String>{
        'short1': 'Yes',
        'huge': 'x' * 2000, // 估算远超 100
        'short2': 'No',
      };
      final batches = splitTokenBatches(flat, maxTokensPerBatch: budget);
      expect(batches.length, 3);
      expect(batches[0], ['short1']);
      expect(batches[1], ['huge']);
      expect(batches[2], ['short2']);
    });

    test('分批后键无遗漏、无重复、顺序一致', () {
      final flat = <String, String>{
        'a': '短',
        'b': 'b' * 500,
        'c': 'Yes',
        'd': 'd' * 800,
        'e': 'No',
      };
      final batches = splitTokenBatches(flat, maxTokensPerBatch: 300);
      final flatKeys = batches.expand((b) => b).toList();
      expect(flatKeys, flat.keys.toList());
      expect(flatKeys.toSet().length, flatKeys.length);
    });

    test('条数上限与 token 预算取先到者', () {
      final flat = {for (var i = 0; i < 10; i++) 'k$i': 'x'};
      final batches = splitTokenBatches(
        flat,
        maxTokensPerBatch: 100000, // token 预算极大
        maxItemsPerBatch: 3, // 条数上限先触发
      );
      expect(batches.map((b) => b.length), [3, 3, 3, 1]);
    });
  });
}
