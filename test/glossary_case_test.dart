/// 模糊替换的**大小写回退**行为，以及内置词库的数据自检。
///
/// 背景：原实现按精确大小写匹配词条，而模组文本里的术语基本出现在句中
/// 小写形态（`... in a blast furnace.`），词库条目却是 Title Case
/// （`Blast Furnace`）。这些位置一律命中不了，英文就原样留在译文里，
/// 是「词条带英文原文」的一大来源。
///
/// 修法是给**多词短语**建一份小写索引作为回退。这里同时锁死「不做回退」
/// 的那一半：单词、全大写缩写仍然只认精确大小写，否则 `{player.name}`、
/// `pehkui:eye_height` 这类标识符会被「翻译」坏。
///
/// 注意：本文件的用例都让「整句被词条完整覆盖」。局部覆盖的结果属于半翻，
/// 会被 half-translation 闸门退回待译队列（`prefilled` 为空），
/// 那样就测不出大小写这一项了。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/builtin_glossary.dart';
import 'package:mc_localizer_flutter/core/cfpa_builtin_glossary.dart';
import 'package:mc_localizer_flutter/core/delta_builtin_glossary.dart';
import 'package:mc_localizer_flutter/core/glossary.dart';
import 'package:mc_localizer_flutter/core/i18ndict_builtin_glossary.dart';
import 'package:mc_localizer_flutter/core/mc1710_builtin_glossary.dart';
import 'package:mc_localizer_flutter/core/mixed_lang.dart';
import 'package:mc_localizer_flutter/core/placeholders.dart';

void main() {
  group('大小写回退：多词短语', () {
    test('句中全小写短语能命中 Title Case 词条', () {
      final (prefilled, _, _) = applyGlossaryFuzzy(
        {'k': 'blast furnace'},
        {'Blast Furnace': '高炉'},
        useFuzzy: true,
      );
      expect(prefilled['k'], '高炉');
    });

    test('词条全小写、文本 Title Case 时也能命中（双向）', () {
      final (prefilled, _, _) = applyGlossaryFuzzy(
        {'k': 'Blast Furnace'},
        {'blast furnace': '高炉'},
        useFuzzy: true,
      );
      expect(prefilled['k'], '高炉');
    });

    test('长短短语竞争时更长者优先（与大小写无关）', () {
      final (prefilled, _, _) = applyGlossaryFuzzy(
        {'k': 'blast furnace array'},
        {
          'Blast Furnace': '高炉',
          'Blast Furnace Array': '高炉阵列',
        },
        useFuzzy: true,
      );
      expect(prefilled['k'], '高炉阵列');
    });

    test('精确大小写仍然优先，回退不会覆盖它', () {
      final (prefilled, _, _) = applyGlossaryFuzzy(
        {'a': 'Blast Furnace', 'b': 'blast furnace'},
        {'Blast Furnace': '高炉', 'blast furnace': '鼓风炉'},
        useFuzzy: true,
      );
      // 两条都是整句精确命中，走的是精确匹配分支
      expect(prefilled['a'], '高炉');
      expect(prefilled['b'], '鼓风炉');
    });

    test('内建场景：句中出现的术语不再原样残留', () {
      // 这是真实踩到的样例：`Blast Furnace` 本就在内置词库里，
      // 但原文写成小写，旧实现替换不到，英文留在了译文中间。
      final (prefilled, _, _) = applyGlossaryFuzzy(
        {'k': 'Obtained by smelting Elemental Echoes in a blast furnace.'},
        {
          'Blast Furnace': '高炉',
          'Elemental Echoes': '元素回响',
          'Obtained by smelting': '通过熔炼',
          'in a': '在',
        },
        useFuzzy: true,
      );
      // 末尾会把「中文之间的空格」压掉，所以是连写
      expect(prefilled['k'], '通过熔炼元素回响在高炉.');
    });
  });

  group('大小写回退：不该放开的地方', () {
    test('单词词条不做回退，标识符字段名不被翻译', () {
      final (prefilled, remaining, _) = applyGlossaryFuzzy(
        {'k': '{player.name}'},
        {'Name': '名称'},
        useFuzzy: true,
      );
      // 未被改动 → 与原句相同 → 归入待译队列，标识符保持原样
      expect(prefilled.containsKey('k'), isFalse);
      expect(remaining['k'], '{player.name}');
    });

    test('单词词条不做回退，注册表 ID 不被翻译', () {
      final (prefilled, remaining, _) = applyGlossaryFuzzy(
        {'k': 'pehkui:eye_height'},
        {'Height': '高度'},
        useFuzzy: true,
      );
      expect(prefilled.containsKey('k'), isFalse);
      expect(remaining['k'], 'pehkui:eye_height');
    });

    test('全大写短语不进小写索引（缩写语义强，忽略大小写易误伤）', () {
      final (prefilled, remaining, _) = applyGlossaryFuzzy(
        {'k': 'max hp'},
        {'MAX HP': '最大生命值'},
        useFuzzy: true,
      );
      expect(prefilled.containsKey('k'), isFalse);
      expect(remaining['k'], 'max hp');

      // 对照组：精确大小写命中照常工作
      final (exact, _, _) = applyGlossaryFuzzy(
        {'k': 'MAX HP'},
        {'MAX HP': '最大生命值'},
        useFuzzy: true,
      );
      expect(exact['k'], '最大生命值');
    });

    test('回退命中的短语仍受「不得注入格式符」约束', () {
      final (prefilled, remaining, _) = applyGlossaryFuzzy(
        {'k': 'deals damage'},
        {'Deals Damage': '对 %s 造成 %d 点伤害'},
        useFuzzy: true,
      );
      expect(prefilled.containsKey('k'), isFalse);
      expect(remaining.containsKey('k'), isTrue);
    });

    test('回退命中后仍受半翻闸门约束', () {
      final (prefilled, remaining, _) = applyGlossaryFuzzy(
        {'k': 'blast furnace is broken'},
        {'Blast Furnace': '高炉'},
        useFuzzy: true,
      );
      // `is broken` 是小写虚词散文 → 判半翻 → 退回引擎
      expect(prefilled.containsKey('k'), isFalse);
      expect(remaining.containsKey('k'), isTrue);
    });
  });

  group('内置词库数据自检', () {
    final entries = builtinGlossary.entries.toList();

    test('没有空键、空值', () {
      for (final e in entries) {
        expect(e.key.trim(), isNotEmpty, reason: '空键：${e.value}');
        expect(e.value.trim(), isNotEmpty, reason: '空值：${e.key}');
      }
    });

    test('格式符与原文一致（含 § 颜色码）', () {
      for (final e in entries) {
        expect(
          checkTranslationKeepsPlaceholders(e.key, e.value),
          isEmpty,
          reason: '「${e.key}」→「${e.value}」格式符不一致',
        );
      }
    });

    test('译文不含半翻残留英文', () {
      for (final e in entries) {
        expect(
          hasResidualEnglish(e.key, e.value),
          isFalse,
          reason: '「${e.key}」→「${e.value}」有未译英文散文'
              '（残留：${findResidualEnglish(e.key, e.value)}）',
        );
      }
    });

    test('译文与原文完全相同只允许出现在纯大写缩写上', () {
      for (final e in entries) {
        if (e.key.trim() != e.value.trim()) continue;
        expect(
          e.key,
          e.key.toUpperCase(),
          reason: '「${e.key}」译成了自己，若非常见缩写请补译文',
        );
      }
    });

    test('非缩写条目的译文应含汉字', () {
      for (final e in entries) {
        final k = e.key;
        // 纯符号、纯数字、全大写缩写不要求中文
        if (!RegExp(r'[A-Za-z]').hasMatch(k)) continue;
        if (k == k.toUpperCase()) continue;
        expect(
          RegExp(r'[\u4e00-\u9fff]').hasMatch(e.value),
          isTrue,
          reason: '「$k」→「${e.value}」没有中文',
        );
      }
    });

    test('内置词库能覆盖常见界面词（防误删）', () {
      for (final k in const [
        'Name',
        'Description',
        'Cancel',
        'Confirm',
        'Blast Furnace',
        'Crafting Table',
      ]) {
        expect(builtinGlossary.containsKey(k), isTrue, reason: '缺少内置词条：$k');
      }
    });

    test('2026-12-05 从用户词库内置的通用词已落地（防误删）', () {
      // 这批词在 CFPA 99664 条里作为独立单词出现 >=3 次，确认为跨模组通用词，
      // 从用户的 116270 条词库筛出后内置，让所有用户开箱即用。
      const added = {
        'Half': '一半',
        'Fire': '火焰',
        'Ender': '末影',
        'Metal': '金属',
        'Structure': '结构',
        'Width': '宽度',
        'Wireless': '无线',
        'Workshop': '工坊',
      };
      for (final e in added.entries) {
        expect(builtinGlossary[e.key], e.value,
            reason: '缺少内置通用词：${e.key}');
      }
    });

    test('合并计数常量与内置词库实际去重结果一致', () {
      final merged = {
        ...builtinGlossary,
        ...cfpaBuiltinGlossary,
        ...mc1710BuiltinGlossary,
        ...i18ndictBuiltinGlossary,
        ...deltaBuiltinGlossary,
      };
      expect(kBuiltinEffectiveGlossaryCount, merged.length);
    });

    test('内置条目可被大小写回退命中（覆盖真实场景）', () {
      final (prefilled, _, _) = applyGlossaryFuzzy(
        {'k': 'blast furnace'},
        builtinGlossary,
        useFuzzy: true,
      );
      expect(prefilled['k'], '高炉');
    });
  });
}
