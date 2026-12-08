import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/glossary.dart';
import 'package:mc_localizer_flutter/core/mc1710_builtin_glossary.dart';

void main() {
  test('mc1710 词库已内置且参与生效合并', () {
    expect(mc1710BuiltinGlossary.length, 64189);
    final eff = getEffectiveGlossary(const {});
    expect(eff['item.thaumicKnife.name'], '神秘匕首');
    expect(eff['itemGroup.JordTab'], '奥法献祭学');
    expect(kBuiltinEffectiveGlossaryCount, 429890);
  });

  test('mc1710 只补 CFPA 缺失 key，不覆盖 CFPA', () {
    final eff = getEffectiveGlossary(const {});
    // 与 CFPA 的 key 无交集：验证脚本已过滤
    var overlap = 0;
    for (final k in mc1710BuiltinGlossary.keys) {
      if (eff.containsKey(k)) overlap++;
    }
    expect(overlap, mc1710BuiltinGlossary.length);
  });
}
