// 词库加载快路径的语义等价回归。
//
// 点击术语表时，词条分类/归一化/生效数统计原先逐条跑正则或复制十万级 Map，
// 实测 3.9 万用户词时合计阻塞 UI 约 426ms。优化后走逐字符扫描与 O(用户词)
// 计数，这里用「优化前的原始实现」逐例对照，保证快路径不改变任何词库语义。
import 'package:mc_localizer_flutter/core/glossary.dart';
import 'package:mc_localizer_flutter/core/glossary_audit.dart';
import 'package:test/test.dart';

final RegExp _refWs = RegExp(r'\s+');

GlossaryTermType _refTermType(String en) =>
    _refWs.hasMatch(en.trim()) ? GlossaryTermType.phrase : GlossaryTermType.word;

String _refNormalize(String en) =>
    en.trim().replaceAll(_refWs, ' ').toLowerCase();

String _refCanonical(String en) => en.trim().replaceAll(_refWs, ' ');

void main() {
  group('分类/归一化快路径与原正则实现等价', () {
    // 覆盖：纯 ASCII、首尾空白、连续空格、制表/换行、空串、
    // 非 ASCII（中文/Unicode 空白）——后者必须回退到正则慢路径。
    const cases = <String>[
      '',
      ' ',
      '   ',
      'Diamond',
      '  Diamond  ',
      'Netherite Ingot',
      '  NETHERITE   INGOT ',
      'a\tb',
      'a\n b',
      'a\u000bb',
      'a\u000cb',
      '\tDiamond\t',
      'copper_ingot',
      'cannot be placed',
      '中文词条',
      ' 中文 词条 ',
      'Diamond\u00a0Ingot',
      '\u3000Diamond\u3000',
      '\u2000Diamond\u2000',
      '钻石\tIngot',
    ];

    test('逐例对照 termTypeOf / normalizeTermKey / canonicalTermKey', () {
      for (final s in cases) {
        final tag = s.codeUnits.join(',');
        expect(termTypeOf(s), _refTermType(s), reason: 'termTypeOf: $tag');
        expect(normalizeTermKey(s), _refNormalize(s),
            reason: 'normalizeTermKey: $tag');
        expect(canonicalTermKey(s), _refCanonical(s),
            reason: 'canonicalTermKey: $tag');
      }
    });
  });

  group('生效词条数只算数字且不构造合并 Map', () {
    const sample = <String, String>{
      'Name': '名称', // 覆盖内置基础词库
      'Netherite Ingot': '下界合金锭', // 可能落在 CFPA 词库
      'only.user.term': '仅用户词条',
      'Duplicate': '重复键',
    };

    test('与 getEffectiveGlossary(...).length 完全一致（含忽略集交叉）', () {
      for (final ignore in <Set<String>>[
        const {},
        {'Name'},
        {'only.user.term'},
        {'Name', 'only.user.term'},
        {'not_in_any_glossary'},
        {'Name', 'not_in_any_glossary'},
      ]) {
        expect(
          effectiveGlossaryCount(sample, ignore: ignore),
          getEffectiveGlossary(sample, ignore: ignore).length,
          reason: 'ignore=$ignore',
        );
      }
    });

    test('空用户词库与空忽略集退化为内置词条总数', () {
      expect(effectiveGlossaryCount(const {}),
          getEffectiveGlossary(const {}).length);
    });

    test('来源计数快照与生效词库口径一致', () {
      final counts = glossarySourceCounts(sample, ignore: {'Name'});
      expect(counts.baseBuiltin, greaterThan(0));
      expect(counts.cfpaBuiltin, greaterThan(0));
      expect(counts.mergedBuiltin, getEffectiveGlossary(const {}).length);
      expect(counts.user, sample.length);
      expect(counts.ignored, 1);
      expect(counts.effective,
          getEffectiveGlossary(sample, ignore: {'Name'}).length);
    });
  });
}
