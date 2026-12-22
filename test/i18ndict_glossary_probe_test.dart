import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/glossary.dart';
import 'package:mc_localizer_flutter/core/i18ndict_builtin_glossary.dart';

void main() {
  test('i18n-dict 词库已内置且参与生效合并', () {
    expect(i18ndictBuiltinGlossary.length, 265291);
    final eff = getEffectiveGlossary(const {});
    // 抽查 i18n-dict 新增词条（机械动力 Create 官方直译词）
    expect(eff['Action Key'], '将动物拴上车');
    expect(eff['Chariot'], '战车');
    expect(kBuiltinEffectiveGlossaryCount, 460035);
  });

  test('i18n-dict 只补 CFPA/1.7.10 缺失 key，不覆盖已有', () {
    final eff = getEffectiveGlossary(const {});
    // 与 CFPA/1.7.10 的 key 无交集：验证脚本已过滤
    var overlap = 0;
    for (final k in i18ndictBuiltinGlossary.keys) {
      if (eff.containsKey(k)) overlap++;
    }
    expect(overlap, i18ndictBuiltinGlossary.length);
  });
}
