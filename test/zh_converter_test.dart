// 繁简转换：常见 mod 名、简体不误伤、繁简混合、检测函数。
import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/zh_converter.dart';

void main() {
  group('繁简转换', () {
    test('常见繁体汉字转简体', () {
      expect(toSimplifiedChinese('機械動力'), '机械动力');
      expect(toSimplifiedChinese('裝備'), '装备');
      expect(toSimplifiedChinese('後'), '后');
      expect(toSimplifiedChinese('裡'), '里');
      expect(toSimplifiedChinese('物品管理器'), '物品管理器');
    });

    test('简体文本不被误转（含简繁两用字）', () {
      expect(toSimplifiedChinese('机械动力'), '机械动力');
      expect(toSimplifiedChinese('什么'), '什么');
      expect(toSimplifiedChinese('坏人'), '坏人');
      expect(toSimplifiedChinese('Just Enough Items 物品管理器'),
          'Just Enough Items 物品管理器');
    });

    test('繁简混合与空串', () {
      expect(toSimplifiedChinese(''), '');
      expect(toSimplifiedChinese('JEI物品管理器'), 'JEI物品管理器');
      expect(toSimplifiedChinese('機械 Create 動力'), '机械 Create 动力');
    });

    test('containsTraditional 能识别是否含繁体字', () {
      expect(containsTraditional('機械'), isTrue);
      expect(containsTraditional('机械'), isFalse);
      expect(containsTraditional('JEI'), isFalse);
      expect(containsTraditional(''), isFalse);
    });
  });
}
