import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/translation_memory.dart';

void main() {
  group('normalizeTmText', () {
    test('小写 + 折叠空白 + 去首尾标点', () {
      expect(normalizeTmText('  Hello,  World!  '), 'hello, world');
    });
    test('保留中间占位符', () {
      expect(normalizeTmText('You got %s.'), 'you got %s');
    });
  });

  group('tmSimilarity', () {
    test('完全相同 = 1', () {
      expect(tmSimilarity('Crafting Table', 'Crafting Table'), 1.0);
    });
    test('微调文案高相似', () {
      final s = tmSimilarity('You need more materials.', 'You need more material.');
      expect(s, greaterThan(0.88));
    });
    test('占位符签名不同 = 0（%s vs %d）', () {
      expect(tmSimilarity('You got %s items', 'You got %d items'), 0.0);
    });
    test('占位符数量不同 = 0', () {
      expect(tmSimilarity('Got %s', 'Got %s and %s'), 0.0);
    });
    test('完全不同低相似', () {
      expect(tmSimilarity('Open the menu', 'Craft a sword'), lessThan(0.5));
    });
  });

  group('TranslationMemory', () {
    test('精确命中得分 1', () {
      final m = TranslationMemory()..remember('Diamond', '钻石');
      final hit = m.findSimilar('Diamond');
      expect(hit, isNotNull);
      expect(hit!.score, 1.0);
      expect(hit.translation, '钻石');
    });

    test('低于阈值不命中', () {
      final m = TranslationMemory()..remember('Open the menu', '打开菜单');
      expect(m.findSimilar('Craft a sword'), isNull);
    });

    test('模糊命中微调文案', () {
      final m = TranslationMemory()
        ..remember('You need more materials.', '你需要更多材料。');
      final hit = m.findSimilar('You need more material.');
      expect(hit, isNotNull);
      expect(hit!.score, greaterThan(0.88));
      expect(hit.translation, '你需要更多材料。');
    });

    test('prefill 剔除已命中并给模糊说明', () {
      final m = TranslationMemory()
        ..remember('You need more materials.', '你需要更多材料。');
      final r = m.prefill({'k1': 'You need more material.', 'k2': 'Craft a sword'});
      expect(r.filled['k1'], '你需要更多材料。');
      expect(r.filled.containsKey('k2'), isFalse);
      expect(r.notes['k1'], contains('TM 模糊复用'));
    });

    test('JSON 往返', () {
      final m = TranslationMemory()
        ..remember('Diamond', '钻石')
        ..remember('Iron', '铁');
      final restored = TranslationMemory.fromJson(m.toJson());
      expect(restored.exact('Diamond'), '钻石');
      expect(restored.length, 2);
    });

    test('坏 JSON 容错', () {
      final m = TranslationMemory.fromJson('{bad json');
      expect(m.length, 0);
    });

    test('save 原子写 + fromFile 往返', () {
      final dir = Directory.systemTemp.createTempSync('tm_test_');
      addTearDown(() => dir.deleteSync(recursive: true));
      final path = '${dir.path}/tm.json';
      final m = TranslationMemory()..remember('Diamond', '钻石');
      m.save(path);
      expect(File(path).existsSync(), isTrue);
      expect(File('$path.tmp').existsSync(), isFalse);
      expect(TranslationMemory.fromFile(path).exact('Diamond'), '钻石');
    });
  });

  group('withTranslationMemory', () {
    test('命中走记忆库，未命中走 backend 并回填', () async {
      final mem = TranslationMemory()..remember('Diamond', '钻石');
      var called = 0;
      final wrapped = withTranslationMemory((flat) async {
        called++;
        return ({for (final k in flat.keys) k: '译:${flat[k]}'}, <String>[]);
      }, mem);
      final (out, notes) = await wrapped({
        'a': 'Diamond',
        'b': 'Iron',
      });
      expect(out['a'], '钻石');
      expect(out['b'], '译:Iron');
      expect(called, 1);
      expect(notes, isEmpty);
      // 第二次全命中，不再请求。
      final (out2, _) = await wrapped({'a': 'Diamond', 'b': 'Iron'});
      expect(out2['b'], '译:Iron');
      expect(called, 1);
      expect(mem.exact('Iron'), '译:Iron');
    });

    test('模糊命中给说明', () async {
      final mem = TranslationMemory()
        ..remember('You need more materials.', '你需要更多材料。');
      final wrapped = withTranslationMemory(
        (flat) async => (<String, String>{}, <String>[]),
        mem,
      );
      final (out, notes) = await wrapped({'k': 'You need more material.'});
      expect(out['k'], '你需要更多材料。');
      expect(notes.join(), contains('模糊复用'));
    });
  });
}
