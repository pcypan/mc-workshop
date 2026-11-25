// 词库治理回归测试：分类 / 归一化 / 相同词条合并覆盖 / 自检 / 排序 / 匹配等价性。
import 'package:mc_localizer_flutter/core/app_config.dart';
import 'package:mc_localizer_flutter/core/builtin_glossary.dart';
import 'package:mc_localizer_flutter/core/glossary.dart';
import 'package:mc_localizer_flutter/core/glossary_audit.dart';
import 'package:test/test.dart';

void main() {
  group('词条分类与归一化', () {
    test('单词 / 短语判定', () {
      expect(termTypeOf('Diamond'), GlossaryTermType.word);
      expect(termTypeOf('copper_ingot'), GlossaryTermType.word);
      expect(termTypeOf('netherite-ingot'), GlossaryTermType.word);
      expect(termTypeOf('Netherite Ingot'), GlossaryTermType.phrase);
      expect(termTypeOf('Cannot be placed here'), GlossaryTermType.phrase);
      expect(termTypeOf('  Diamond  '), GlossaryTermType.word);
      expect(termTypeLabel(GlossaryTermType.word), '单词');
      expect(termTypeLabel(GlossaryTermType.phrase), '短语');
    });

    test('归一化忽略大小写 / 首尾空格 / 连续空白', () {
      expect(normalizeTermKey('  NETHERITE   INGOT '), 'netherite ingot');
      expect(normalizeTermKey('Diamond'), normalizeTermKey(' diamond '));
      expect(canonicalTermKey('  NETHERITE   INGOT '), 'NETHERITE INGOT');
    });

    test('译文质量：纯中文 > 残留英文 > 无中文', () {
      expect(
        translationQuality('钻石') > translationQuality('Diamond 钻'),
        isTrue,
      );
      expect(
        translationQuality('Diamond 钻') > translationQuality('Diamond'),
        isTrue,
      );
      expect(translationQuality('') < 0, isTrue);
    });

    test('统计单词/短语/重复组', () {
      final s = analyzeGlossary({
        'Diamond': '钻石',
        'Netherite Ingot': '下界合金锭',
        'diamond': '钻石（变体）',
        'Copper': '铜',
      });
      expect(s.total, 4);
      expect(s.words, 3);
      expect(s.phrases, 1);
      expect(s.duplicateGroups, 1);
      expect(s.duplicateExtra, 1);
    });
  });

  group('相同词条自动合并覆盖', () {
    test('合并后保留质量最高的译文，且不再有重复', () {
      final merged = mergeDuplicateTerms({
        'Diamond': 'Diamond 钻',
        'diamond': '钻石',
        ' DIAMOND ': 'Diamond 钻石',
      });
      expect(merged.glossary.length, 1);
      expect(merged.glossary.values.single, '钻石');
      expect(merged.mergedCount, 2);
      expect(analyzeGlossary(merged.glossary).duplicateGroups, 0);
    });

    test('优先保留内置词库里的写法，保证精确匹配不失效', () {
      final k = builtinGlossary.keys.firstWhere((e) => e.isNotEmpty);
      final variant = ' ${k.toUpperCase()} ';
      final merged = mergeDuplicateTerms({variant: '新译文', k: '旧译文'});
      expect(merged.glossary.containsKey(k), isTrue);
      expect(merged.glossary.length, 1);
    });

    test('upsertTerm：主动写入相同词条时合并覆盖，不新增重复键', () {
      final g = <String, String>{'Netherite Ingot': '下界合金锭'};
      final idx = buildTermIndex(g);
      final r = upsertTerm(g, idx, '  NETHERITE   INGOT ', '下界合金锭（新）');
      expect(r.isOverwrite, isTrue);
      expect(r.renamed, isTrue);
      expect(r.key, 'Netherite Ingot');
      expect(g.length, 1);
      expect(g['Netherite Ingot'], '下界合金锭（新）');
    });

    test('upsertTerm：不同词条正常新增并登记类型', () {
      final g = <String, String>{'A': '甲'};
      final idx = buildTermIndex(g);
      final r = upsertTerm(g, idx, 'Blue Ice', '蓝冰');
      expect(r.isOverwrite, isFalse);
      expect(termTypeOf(r.key), GlossaryTermType.phrase);
      expect(g.length, 2);
    });

    test('upsertTerms：批量导入一次建索引，统计准确', () {
      final g = <String, String>{'A': '甲'};
      final r = upsertTerms(g, {
        'a': '甲新',
        'B C': '乙',
        ' b   c ': '乙新',
      });
      expect(r.added, 1);
      expect(r.overwritten, 2);
      expect(r.mergedWritings, 2);
      expect(g.length, 2);
      expect(g['A'], '甲新');
      expect(g['B C'], '乙新');
      expect(analyzeGlossary(g).duplicateGroups, 0);
    });

    test('findEquivalentKey 能命中大小写变体', () {
      expect(
        findEquivalentKey({'Netherite Ingot': '下界合金锭'}, 'netherite ingot'),
        'Netherite Ingot',
      );
      expect(findEquivalentKey({'A': '甲'}, 'B'), isNull);
    });
  });

  group('自动回填仍受保护（不覆盖手改词条）', () {
    test('归一化后已存在则跳过，也不产生重复键', () {
      final cfg = AppConfig(dataDir: '.');
      cfg.glossary = {'Diamond': '钻石'};
      expect(cfg.mergeBackGlossary({'diamond': '劣质机翻'}), 0);
      expect(cfg.glossary['Diamond'], '钻石');
      expect(cfg.glossary.length, 1);
      expect(cfg.mergeBackGlossary({'Emerald': '绿宝石'}), 1);
      expect(cfg.glossary.length, 2);
    });
  });

  group('词库自检', () {
    final bad = <String, String>{
      '': '空键',
      'Empty': '',
      ' spaced ': ' 带空格 ',
      'Diamond': 'Diamond 钻',
      'diamond': '钻石',
      // 真·整句没译：像散文（≥3 个英文词、含小写实词）。
      // 单位/缩写/命令语法/专名那些「故意保留英文」的不再报，
      // 否则 38,137 条真实词库里会报 198 条、全部误报（见 glossary_audit.dart）。
      'NoChinese': 'this entry is still english',
      'Long': '中文' * 40,
      'Ctrl': '钻\u0001石',
      'Fmt': '含 %s 的译文',
      'Same1': '同一个',
      'Same2': '同一个',
      // 真半翻样例：中文里残留成句英文（全小写 + 含虚词），且片段出自原文。
      // 注：`Diamond 钻` 这类「孤立首字母大写词」新判据不再报——否则
      // `按 ALT` / `铁锭 (JEI)` 等合法译文会被误杀（见 mixed_lang.dart）。
      'Blocks marked in red': '标红的 blocks marked in red',
    };

    test('能检出各类问题并给出全量计数', () {
      final r = auditGlossary(bad);
      expect(r.counts[GlossaryIssueKind.emptyKey], 1);
      expect(r.counts[GlossaryIssueKind.emptyValue], 1);
      expect(r.counts[GlossaryIssueKind.duplicate], 1);
      expect(r.counts[GlossaryIssueKind.untrimmed], greaterThan(0));
      expect(r.counts[GlossaryIssueKind.residualEnglish], greaterThan(0));
      expect(r.counts[GlossaryIssueKind.noCjk], greaterThan(0));
      expect(r.counts[GlossaryIssueKind.tooLong], greaterThan(0));
      expect(r.counts[GlossaryIssueKind.placeholder], greaterThan(0));
      expect(r.counts[GlossaryIssueKind.controlChar], greaterThan(0));
      expect(r.counts[GlossaryIssueKind.sameTranslation], greaterThan(0));
      expect(r.totalIssues, greaterThan(0));
      expect(r.fixableCount, greaterThan(0));
      expect(r.issues.length, lessThanOrEqualTo(12 * GlossaryIssueKind.values.length));
    });

    test('报告文本含统计与明细，可直接复制', () {
      final text = auditGlossary(bad).toText();
      expect(text, contains('词库自检报告'));
      expect(text, contains('单词'));
      expect(text, contains('短语'));
      expect(text, contains('明细'));
    });

    test('干净词库自检无问题', () {
      final r = auditGlossary({'Diamond': '钻石', 'Blue Ice': '蓝冰'});
      expect(r.totalIssues, 0);
      expect(r.fixableCount, 0);
    });

    test('一键修复：删空项 / 整理空格 / 清控制字符 / 合并重复', () {
      final fix = autoFixGlossary({
        ' Diamond ': ' 钻石 ',
        'diamond': '钻石（更完整）',
        '': '空键',
        'Empty': '',
        'Ctrl': '钻\u0001石',
        'Blue Ice': '蓝冰',
      });
      expect(fix.glossary.containsKey(''), isFalse);
      expect(fix.glossary.containsKey('Empty'), isFalse);
      expect(fix.removed, 2);
      expect(fix.merged, greaterThan(0));
      expect(fix.cleaned, greaterThan(0));
      expect(analyzeGlossary(fix.glossary).duplicateGroups, 0);
      expect(fix.glossary.values.every((v) => v == v.trim()), isTrue);
      expect(fix.glossary.values.every((v) => !v.contains('\u0001')), isTrue);
      expect(fix.glossary['Blue Ice'], '蓝冰');
      expect(fix.summary, contains('合并相同词条'));
    });

    test('一键修复不擅自改动提示类译文', () {
      final fix = autoFixGlossary({
        'Keep': 'Diamond 钻',
        'Long': '中文' * 40,
      });
      expect(fix.glossary['Keep'], 'Diamond 钻');
      expect(fix.glossary['Long'], '中文' * 40);
    });
  });

  group('排序', () {
    final entries = [
      const MapEntry<String, String>('Zebra', '斑马'),
      const MapEntry<String, String>('apple', '苹果'),
      const MapEntry<String, String>('Netherite Ingot', '下界合金锭'),
    ];

    test('英文 A→Z / Z→A', () {
      expect(
        sortGlossaryEntries(entries, GlossarySort.enAsc)
            .map((e) => e.key)
            .toList(),
        ['apple', 'Netherite Ingot', 'Zebra'],
      );
      expect(
        sortGlossaryEntries(entries, GlossarySort.enDesc)
            .map((e) => e.key)
            .first,
        'Zebra',
      );
    });

    test('短语优先 / 单词优先', () {
      expect(
        sortGlossaryEntries(entries, GlossarySort.phraseFirst)
            .map((e) => e.key)
            .first,
        'Netherite Ingot',
      );
      expect(
        sortGlossaryEntries(entries, GlossarySort.wordFirst)
            .map((e) => e.key)
            .last,
        'Netherite Ingot',
      );
    });

    test('长度与中文排序', () {
      expect(
        sortGlossaryEntries(entries, GlossarySort.lengthDesc)
            .map((e) => e.key)
            .first,
        'Netherite Ingot',
      );
      expect(
        sortGlossaryEntries(entries, GlossarySort.zhAsc)
            .map((e) => e.key)
            .first,
        'Netherite Ingot',
      );
    });

    test('返回新列表，不改动入参顺序', () {
      final before = entries.map((e) => e.key).toList();
      sortGlossaryEntries(entries, GlossarySort.enDesc);
      expect(entries.map((e) => e.key).toList(), before);
    });
  });

  group('分类参与模糊匹配（默认等价）', () {
    const g = {
      'Netherite': '下界合金',
      'Ingot': '锭',
      'Netherite Ingot': '下界合金锭',
    };
    const flat = {
      'k1': 'Netherite Ingot',
      'k2': 'Diamond Sword',
      'k3': 'Netherite',
    };

    test('不传 / 传 null termTypes 结果完全一致', () {
      final a = applyGlossaryFuzzy(flat, g);
      final b = applyGlossaryFuzzy(flat, g, termTypes: null);
      expect(a.$1, b.$1);
      expect(a.$2, b.$2);
      expect(a.$3, b.$3);
    });

    test('短语整体优先命中（长词优先）', () {
      final r = applyGlossaryFuzzy(flat, g);
      expect(r.$1['k1'], '下界合金锭');
    });

    test('仅单词 / 仅短语过滤生效', () {
      const onlyWords = {'Netherite': '下界合金', 'Ingot': '锭'};
      const one = {'k': 'Netherite Ingot'};
      final word = applyGlossaryFuzzy(
        one,
        onlyWords,
        termTypes: {GlossaryTermType.word},
      );
      final phrase = applyGlossaryFuzzy(
        one,
        onlyWords,
        termTypes: {GlossaryTermType.phrase},
      );
      expect(word.$1['k'], isNotNull);
      expect(phrase.$1['k'], isNull);
      expect(phrase.$2['k'], 'Netherite Ingot');
    });

    test('精确匹配不受类型过滤影响', () {
      final r = applyGlossaryFuzzy(
        const {'k': 'Netherite'},
        const {'Netherite': '下界合金'},
        termTypes: {GlossaryTermType.phrase},
      );
      expect(r.$1['k'], '下界合金');
    });

    test('AppConfig.fuzzyTermTypes 映射', () {
      final cfg = AppConfig(dataDir: '.');
      expect(cfg.fuzzyTermTypes, isNull);
      cfg.fuzzyTermMode = 'phrase';
      expect(cfg.fuzzyTermTypes, {GlossaryTermType.phrase});
      cfg.fuzzyTermMode = 'word';
      expect(cfg.fuzzyTermTypes, {GlossaryTermType.word});
      cfg.fuzzyTermMode = 'unknown';
      expect(cfg.fuzzyTermTypes, isNull);
    });
  });
}
