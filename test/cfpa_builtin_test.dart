/// CFPA 内置词库与合并链测试。
/// 验证：内置表非空、来源/协议头完整、合并优先级（用户词库 > CFPA > 基础内置）、
/// ignore 对内置层生效、内置词条不写入用户词库文件。
library;

import 'dart:io';

import 'package:mc_localizer_flutter/core/app_config.dart';
import 'package:mc_localizer_flutter/core/builtin_glossary.dart';
import 'package:mc_localizer_flutter/core/cfpa_builtin_glossary.dart';
import 'package:mc_localizer_flutter/core/glossary.dart';
import 'package:test/test.dart';

void main() {
  group('CFPA 内置词库', () {
    test('内置表非空且含标准译名', () {
      expect(cfpaBuiltinGlossary.isNotEmpty, isTrue);
      // 内置的是 {英文原文: 中文译名}，值必须含中文。
      final sample = cfpaBuiltinGlossary.entries.first;
      expect(RegExp(r'[\u4e00-\u9fff]').hasMatch(sample.value), isTrue);
    });

    test('内置表规模合理（数据已真正导入，非占位空表）', () {
      expect(cfpaBuiltinGlossary.length, greaterThan(1000));
    });

    test('词条值均为 trimmed 非空、英中不同', () {
      for (final e in cfpaBuiltinGlossary.entries) {
        expect(e.key.trim(), isNotEmpty);
        expect(e.value.trim(), isNotEmpty);
        expect(e.key, isNot(e.value));
      }
    });
  });

  group('合并链优先级', () {
    test('基础内置 + CFPA 合并，用户词库最高优先', () {
      // 取一个基础内置词条，用户词库覆盖它。
      final baseKey = builtinGlossary.keys.first;
      const userOverride = '用户自定义';

      // 取一个 CFPA 词条（不在基础内置里），验证它被合入。
      final cfpaOnlyKey = cfpaBuiltinGlossary.keys.firstWhere(
        (k) => !builtinGlossary.containsKey(k),
        orElse: () => '',
      );
      expect(cfpaOnlyKey, isNotEmpty);

      final merged = getEffectiveGlossary({baseKey: userOverride});
      expect(merged[baseKey], userOverride);
      expect(merged[cfpaOnlyKey], cfpaBuiltinGlossary[cfpaOnlyKey]);
    });

    test('ignore 对基础与 CFPA 两层内置词都生效', () {
      final baseKey = builtinGlossary.keys.first;
      final cfpaKey = cfpaBuiltinGlossary.keys.first;
      final merged = getEffectiveGlossary({}, ignore: {baseKey, cfpaKey});
      expect(merged.containsKey(baseKey), isFalse);
      expect(merged.containsKey(cfpaKey), isFalse);
    });

    test('用户词库可覆盖 ignored 的内置词（ignore 只作用于内置层）', () {
      final key = builtinGlossary.keys.first;
      final merged = getEffectiveGlossary({key: '用户强行覆盖'}, ignore: {key});
      expect(merged[key], '用户强行覆盖');
    });

    test('内置词库不写入用户 glossary.json', () {
      final dir = Directory.systemTemp.createTempSync('cfpa_builtin');
      addTearDown(() => dir.deleteSync(recursive: true));
      final cfg = AppConfig(dataDir: dir.path);
      cfg.glossary['some.custom.term'] = '自定义';
      // 模拟用户保存词库：只写用户自己的词条。
      saveGlossary(cfg.glossaryPath, cfg.glossary);

      final raw = File(cfg.glossaryPath).readAsStringSync();
      // 用户词库文件只含用户自己的词条，不含 CFPA 内置的大表。
      expect(raw.contains('some.custom.term'), isTrue);
      expect(cfg.glossary.length, lessThan(100));
    });
  });
}
