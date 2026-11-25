// 模糊预填闸门：只接受「完整」的替换结果。
//
// 这一组锁的是架构性缺陷，不是数据问题：模糊子短语替换没有翻译能力，
// 它只能把词库里有的词换掉，剩下的原样留着。旧实现在「结果 != 原文」
// 时就当作译文收下，于是半成品直接进了语言文件。
//
// 语料取自真实模组（8,541 条 en_us），下列用例都是真实字符串。
import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/glossary.dart';
import 'package:mc_localizer_flutter/core/mixed_lang.dart';

void main() {
  group('isIncompleteTranslation 覆盖度判据', () {
    test('残留英文单词 → 未完整', () {
      // 真实案例：传送石碑模组、精妙核心模组
      expect(isIncompleteTranslation('Manage 传送石碑'), isTrue);
      expect(isIncompleteTranslation('Personal 设置'), isTrue);
      expect(isIncompleteTranslation('玩家 Homes'), isTrue);
      expect(isIncompleteTranslation('Fix 原版传送 Bug'), isTrue);
      expect(isIncompleteTranslation('空闲 Timeout'), isTrue);
    });

    test('全中文 / 纯标点 / 格式符 → 完整', () {
      expect(isIncompleteTranslation('管理传送石碑'), isFalse);
      expect(isIncompleteTranslation('，'), isFalse); // 标点本地化
      expect(isIncompleteTranslation('排序: %s'), isFalse);
      expect(isIncompleteTranslation('§6传说武器§r'), isFalse);
      expect(isIncompleteTranslation('已丢弃%s槽位中的物品'), isFalse);
      expect(isIncompleteTranslation('{player.name} 的消息'), isFalse);
    });

    test('单字母记号不算残留（x2 / 3s 是游戏通用写法）', () {
      expect(isIncompleteTranslation('下界合金锭 x2'), isFalse);
      expect(isIncompleteTranslation('持续 3s'), isFalse);
    });

    test('空串视为未完整', () {
      expect(isIncompleteTranslation(''), isTrue);
      expect(isIncompleteTranslation(null), isTrue);
    });
  });

  group('hasAdjacentRepeatedCjk 形态判据', () {
    test('相邻重复中文 → 判定为拼装缺陷', () {
      // 全部是真实产出
      expect(hasAdjacentRepeatedCjk('传送传送门'), isTrue); // Warp Portal
      expect(hasAdjacentRepeatedCjk('传送板冷却时间时间'), isTrue); // Warp Plate Cooldown Time
      expect(hasAdjacentRepeatedCjk('铜火焰火焰'), isTrue); // Copper Fire Flame
      expect(hasAdjacentRepeatedCjk('小地图地图类型覆盖层'), isTrue); // Minimap Map Type Overlay
    });

    test('正常译文不误判', () {
      expect(hasAdjacentRepeatedCjk('下界路标石'), isFalse);
      expect(hasAdjacentRepeatedCjk('允许的可见性（已弃用）'), isFalse);
      // 单字叠词是正常中文，不在本判据范围内
      expect(hasAdjacentRepeatedCjk('看看这个'), isFalse);
      expect(hasAdjacentRepeatedCjk('试试'), isFalse);
    });
  });

  group('isPrefillUsable 闸门入口', () {
    test('两条检查合成的结果', () {
      expect(isPrefillUsable('管理传送石碑'), isTrue);
      expect(isPrefillUsable('Manage 传送石碑'), isFalse, reason: '残留英文');
      expect(isPrefillUsable('火焰火焰'), isFalse, reason: '相邻重复');
      expect(isPrefillUsable(''), isFalse);
    });
  });

  group('applyGlossaryFuzzy 在真实模组字符串上的行为', () {
    // 刻意只收部分词：模拟「真实词库只覆盖了部分术语」的常态
    const g = <String, String>{
      'Waystone': '路标石',
      'Timeout': '超时',
      'Idle': '空闲',
      'Fire': '火焰',
      'Flame': '火焰',
      'Warp': '传送',
      'Portal': '传送门',
    };

    test('只译了一半 → 退回引擎，不预填', () {
      final (prefilled, remaining, fuzzy) = applyGlossaryFuzzy(
        {
          'a': 'Manage Waystone', // Manage 不在词库 → 会留英文
          'b': 'Personal Settings', // 两个词都不在 → 只剩英文
          'c': 'Idle', // 全译
        },
        g,
        useFuzzy: true,
      );
      expect(prefilled.containsKey('a'), isFalse, reason: 'Manage 未译完不得预填');
      expect(prefilled.containsKey('b'), isFalse);
      expect(prefilled['c'], '空闲');
      expect(remaining.containsKey('a'), isTrue);
      expect(remaining.containsKey('b'), isTrue);
      expect(fuzzy.contains('c'), isFalse,
          reason: 'Idle 是整句精确命中，不算「模糊替换」');
      expect(fuzzy.contains('a'), isFalse, reason: '被拦下的不计入模糊命中数');
    });

    test('两个相邻词条译法相同 → 拼出重复中文，退回引擎', () {
      final (prefilled, remaining, _) = applyGlossaryFuzzy(
        {'k': 'Fire Flame'},
        g,
        useFuzzy: true,
      );
      expect(prefilled.containsKey('k'), isFalse, reason: '火焰火焰 应被拦下');
      expect(remaining['k'], 'Fire Flame');
    });

    test('整句都被词库覆盖 → 正常预填（不误伤纯拼装）', () {
      final (prefilled, remaining, fuzzy) = applyGlossaryFuzzy(
        {'k': 'Warp Portal'},
        const {'Warp': '传送', 'Portal': '门'},
        useFuzzy: true,
      );
      expect(prefilled['k'], '传送门');
      expect(remaining, isEmpty);
      expect(fuzzy.contains('k'), isTrue);
    });
  });
}
