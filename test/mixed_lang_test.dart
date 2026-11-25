/// 「半翻」判定与四道闸门的回归测试。
///
/// 背景：模糊子短语替换会把认识的词换成中文、其余原样留着，产出
/// `Only single %s can be used 位于 %s` 这类半成品。旧实现三道闸门都只做
/// 「含不含中文」的二元判断，半成品必然通关并写进语言文件。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/glossary.dart';
import 'package:mc_localizer_flutter/core/glossary_audit.dart';
import 'package:mc_localizer_flutter/core/mixed_lang.dart';
import 'package:mc_localizer_flutter/core/quality.dart';

void main() {
  group('findResidualEnglish 判据', () {
    test('拦下真半翻：全小写 + 含虚词 + 片段出自原文', () {
      const cases = <String, String>{
        'Blocks marked in red': '标红的 blocks marked in red',
        'Hold ALT for more info': '按住 ALT for more info',
        'Black Pink in your area!': '黑色粉色 in your area!',
        'This PC is not supported': '这台电脑 is not supported',
        'You increased Soul': 'you increased 灵魂',
        'Craft a Redstone Comparator with three Stone':
            '合成 a Redstone 比较器 with three 石头',
      };
      cases.forEach((src, dst) {
        expect(findResidualEnglish(src, dst), isNotEmpty,
            reason: '应判为半翻：$dst');
      });
    });

    test('放行模组名（Title Case 多词）', () {
      expect(findResidualEnglish('Just Enough Resources', '仅限 1.16 优化 Just Enough Resources'),
          isEmpty);
      expect(findResidualEnglish('Deep Mob Learning', 'Deep Mob Learning 支持'), isEmpty);
      expect(findResidualEnglish('Open Parties and Claims', '将 Open Parties and Claims 模组显示为覆盖层'),
          isEmpty);
    });

    test('放行孤立英文词与缩写', () {
      expect(findResidualEnglish('Press ALT', '按 ALT'), isEmpty);
      expect(findResidualEnglish('Stone', '石头 (Stone)'), isEmpty);
      expect(findResidualEnglish('JEI overlay', 'JEI 悬浮层'), isEmpty);
    });

    test('放行纯中文与颜色码', () {
      expect(findResidualEnglish('§aDone§r', '§a完成§r'), isEmpty);
      expect(findResidualEnglish('Diamond', '钻石'), isEmpty);
      expect(findResidualEnglish('', ''), isEmpty);
    });

    test('原文里没有的英文不算「没译完」', () {
      // 译文自己造的英文属另一类问题，不应混进本判据
      expect(findResidualEnglish('Diamond', '钻石 in your area'), isEmpty);
    });

    test('纯英文译文不归本类（属「未翻译」，由调用方另判）', () {
      expect(findResidualEnglish('Hello world', 'Hello world'), isEmpty);
    });
  });

  group('闸门一：模糊预填不得收下半翻', () {
    test('半翻结果退回待译队列，不进 prefilled', () {
      // 词库只有 Redstone / Stone，句子其余部分是英文 → 替换后仍是半翻
      final (prefilled, remaining, fuzzy) = applyGlossaryFuzzy(
        {'k': 'Craft a Redstone Comparator with three Stone'},
        {'Redstone': '红石', 'Stone': '石头'},
        useFuzzy: true,
      );
      expect(prefilled.containsKey('k'), isFalse, reason: '半翻不得作为预填结果');
      expect(fuzzy.contains('k'), isFalse, reason: '不应记为「模糊命中」');
      expect(remaining['k'], 'Craft a Redstone Comparator with three Stone',
          reason: '必须退回真正的翻译引擎');
    });

    test('合法子短语替换仍照常预填（不误伤模糊功能）', () {
      // 整句精确命中走的是另一条分支（glossary[en] 直接命中），
      // 这里刻意构造只可能由模糊替换产生的输入。
      final (prefilled, remaining, fuzzy) = applyGlossaryFuzzy(
        {'k': 'Netherite Ingot x2'},
        {'Netherite Ingot': '下界合金锭'},
        useFuzzy: true,
      );
      expect(prefilled['k'], '下界合金锭 x2');
      expect(remaining, isEmpty);
      expect(fuzzy.contains('k'), isTrue, reason: '属模糊命中，不是整句精确命中');
    });

    test('整句精确命中不受影响', () {
      final (prefilled, _, _) = applyGlossaryFuzzy(
        {'k': 'Iron Ingot'},
        {'Iron Ingot': '铁锭'},
        useFuzzy: true,
      );
      expect(prefilled['k'], '铁锭');
    });
  });

  group('闸门二：质检须显性报出半翻', () {
    test('报 mixed_language 且不计入已翻译', () {
      final r = checkQuality(
        {'a': 'Blocks marked in red', 'b': 'Diamond'},
        {'a': '标红的 blocks marked in red', 'b': '钻石'},
      );
      final mixed = r.issues.where((i) => i.type == 'mixed_language').toList();
      expect(mixed.length, 1);
      expect(mixed.single.severity, 'error');
      expect(mixed.single.detail, contains('blocks marked in red'));
      // 半成品不是译文：覆盖率必须如实下降（1/2 而非 2/2）
      expect(r.summary.translated, 1);
      expect(r.summary.coverage, 50.0);
    });

    test('正常译文不受影响', () {
      final r = checkQuality({'a': 'Stone'}, {'a': '石头'});
      expect(r.issues.where((i) => i.type == 'mixed_language'), isEmpty);
      expect(r.summary.coverage, 100.0);
    });
  });

  group('闸门三：词库自检判据收紧', () {
    test('只报真半翻，不再对模组名刷屏', () {
      final g = <String, String>{
        'Blocks marked in red': '标红的 blocks marked in red',
        'Deep Mob Learning': 'Deep Mob Learning 支持',
        'Just Enough Resources': '优化 Just Enough Resources',
        'Press ALT': '按 ALT',
        'Diamond': '钻石',
      };
      final r = auditGlossary(g);
      final n = r.counts[GlossaryIssueKind.residualEnglish] ?? 0;
      expect(n, 1, reason: '只有第一条是真半翻，其余为合法英文残留');
    });
  });
  group('闸门四：子短语替换不得注入格式指示符', () {
    test('译文带原文片段没有的 %d 时，该词条当作未命中', () {
      // 真实词库里确有「key 被截断成句子残片、译文却带 %d」的条目。
      // 若参与替换，会把 %d 注入原本没有实参的句子，游戏内 Formatter 抛异常。
      final (prefilled, remaining, _) = applyGlossaryFuzzy(
        {'k': 'Chance on hit to rip the life from a target'},
        {'Chance on hit to rip the life from a': '命中时有几率从生命值低于%d%%的目标'},
        useFuzzy: true,
      );
      expect(prefilled.containsKey('k'), isFalse, reason: '不得注入 %d');
      expect(remaining.containsKey('k'), isTrue);
    });

    test('原文片段自带同名占位符时正常替换', () {
      // 用小写形态走大小写回退（不是整句精确命中），才能真的经过替换层；
      // 且输出不含残留英文，避免被覆盖度闸门先拦下，从而隔离本层。
      final (prefilled, _, _) = applyGlossaryFuzzy(
        {'k': 'deals %d damage'},
        {'Deals %d damage': '造成 %d 点伤害'},
        useFuzzy: true,
      );
      expect(prefilled['k'], '造成 %d 点伤害');
    });

    test('残留英文时仍被覆盖度闸门拦下（即使占位符一致）', () {
      // 占位符对得上，但有 leftover 英文 → 仍是半成品，不得预填。
      final (prefilled, remaining, _) = applyGlossaryFuzzy(
        {'k': 'Deals %d damage Piercing'},
        {'Deals %d damage': '造成 %d 点伤害'},
        useFuzzy: true,
      );
      expect(prefilled.containsKey('k'), isFalse);
      expect(remaining.containsKey('k'), isTrue);
    });

    test('多出计数也算注入（%s → %s %s）', () {
      final (prefilled, remaining, _) = applyGlossaryFuzzy(
        {'k': 'deals damage'},
        {'Deals damage': '对 %s 和 %s 造成伤害'},
        useFuzzy: true,
      );
      expect(prefilled.containsKey('k'), isFalse);
      expect(remaining.containsKey('k'), isTrue);
    });

    test('§ 颜色码不受此限（中文补 §r 复位是常规做法）', () {
      final (prefilled, _, _) = applyGlossaryFuzzy(
        {'k': '§6Legendary Weapon'},
        {'§6Legendary Weapon': '§6传说武器§r'},
        useFuzzy: true,
      );
      expect(prefilled['k'], '§6传说武器§r');
    });
  });
}
