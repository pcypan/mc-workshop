import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/builtin_glossary.dart';
import 'package:mc_localizer_flutter/core/cfpa_builtin_glossary.dart';
import 'package:mc_localizer_flutter/core/delta_builtin_glossary.dart';
import 'package:mc_localizer_flutter/core/glossary.dart';
import 'package:mc_localizer_flutter/core/i18ndict_builtin_glossary.dart';
import 'package:mc_localizer_flutter/core/mc1710_builtin_glossary.dart';

void main() {
  test('增量层已内置且参与生效合并', () {
    expect(deltaBuiltinGlossary.length, 30145);
    final eff = getEffectiveGlossary(const {});
    // 抽查 1.21 新生态词条（Cobblemon 捕获率说明）
    expect(eff['4× on sleeping Pokémon'], '若目标进入睡眠，捕获率×4');
    expect(kBuiltinEffectiveGlossaryCount, 460035);
  });

  test('增量层只补前四层缺失 key，不与任何一层重叠', () {
    var overlap = 0;
    for (final k in deltaBuiltinGlossary.keys) {
      if (builtinGlossary.containsKey(k) ||
          cfpaBuiltinGlossary.containsKey(k) ||
          mc1710BuiltinGlossary.containsKey(k) ||
          i18ndictBuiltinGlossary.containsKey(k)) {
        overlap++;
      }
    }
    expect(overlap, 0);
  });

  test('增量层不含被抠掉占位符的坏条目', () {
    final badSpec = RegExp(r'%[sdf]|%%|\$\{');
    final bad = <String>[];
    deltaBuiltinGlossary.forEach((en, zh) {
      if (badSpec.hasMatch(en) || badSpec.hasMatch(zh)) bad.add(en);
    });
    expect(bad, isEmpty, reason: '带格式指示符的词条必须整对丢弃：${bad.take(5)}');
  });
}
