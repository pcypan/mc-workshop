import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/context_prompt.dart';
import 'package:mc_localizer_flutter/core/dual_verify.dart';
import 'package:mc_localizer_flutter/core/openai_translate.dart';

void main() {
  group('buildContextPrompt', () {
    test('注入相关术语（与批次词条有交集）', () {
      final p = buildContextPrompt(
        '基线提示',
        glossary: const {'Iron Ingot': '铁锭', 'Dragon Egg': '龙蛋'},
        batchKeys: const ['item.iron_ingot.name'],
      );
      expect(p, contains('基线提示'));
      expect(p, contains('Iron Ingot = 铁锭'));
    });

    test('不相关术语排在相关术语之后', () {
      final p = buildContextPrompt(
        '基线',
        glossary: const {'Dragon Egg': '龙蛋', 'Iron Ingot': '铁锭'},
        batchKeys: const ['Iron Ingot'],
      );
      final iron = p.indexOf('Iron Ingot = 铁锭');
      final dragon = p.indexOf('Dragon Egg = 龙蛋');
      expect(iron, lessThan(dragon));
    });

    test('注入同批词条清单', () {
      final p = buildContextPrompt('基线', batchKeys: const ['Diamond', 'Pickaxe']);
      expect(p, contains('本批词条'));
      expect(p, contains('- Diamond'));
      expect(p, contains('- Pickaxe'));
    });

    test('超量词条截断并提示省略数', () {
      final keys = List.generate(50, (i) => 'Key $i');
      final p = buildContextPrompt('基线', batchKeys: keys, maxKeys: 10);
      expect(p, contains('其余 40 条省略'));
    });

    test('短词不做子串误匹配（不因 Stone 含 on 就判相关）', () {
      final p = buildContextPrompt(
        '基线',
        glossary: const {'On': '开', 'Stone Block': '石砖'},
        batchKeys: const ['Stone Block'],
      );
      // 'Stone Block' 是相关术语排前；'On' 是短词，未被 'stone block' 子串误命中，排后。
      expect(p.indexOf('Stone Block = 石砖'), lessThan(p.indexOf('On = 开')));
    });
  });

  group('mergeDualTranslations', () {
    test('一致译文静默通过', () {
      final r = mergeDualTranslations(
        source: const {'k': 'Diamond'},
        primary: const {'k': '钻石'},
        secondary: const {'k': '钻石'},
      );
      expect(r.translations['k'], '钻石');
      expect(r.disagreements, isEmpty);
      expect(r.rescued, 0);
    });

    test('不一致记分歧但保留主译文', () {
      final r = mergeDualTranslations(
        source: const {'k': 'Crafting Table'},
        primary: const {'k': '工作台'},
        secondary: const {'k': '制作台'},
      );
      expect(r.translations['k'], '工作台');
      expect(r.disagreements.length, 1);
      expect(r.disagreements.first.secondary, '制作台');
    });

    test('主译文占位符坏、次译文可用 → 抢救', () {
      final r = mergeDualTranslations(
        source: const {'k': 'You got %d items'},
        primary: const {'k': '你获得了物品'},
        secondary: const {'k': '你获得了 %d 个物品'},
      );
      expect(r.translations['k'], '你获得了 %d 个物品');
      expect(r.rescued, 1);
    });

    test('主译文缺失用原文兜底', () {
      final r = mergeDualTranslations(
        source: const {'k': 'Diamond'},
        primary: const {},
        secondary: const {'k': '钻石'},
      );
      expect(r.translations['k'], '钻石');
      expect(r.rescued, 1);
    });
  });

  group('withDualVerification', () {
    test('次模型失败静默降级为主译文', () async {
      final wrapped = withDualVerification(
        (flat) async => ({for (final k in flat.keys) k: '主:${flat[k]}'}, <String>[]),
        (flat) async => throw Exception('network'),
      );
      final (out, warnings) = await wrapped({'k': 'Diamond'});
      expect(out['k'], '主:Diamond');
      expect(warnings, isEmpty);
    });

    test('次模型成功给分歧提示', () async {
      final wrapped = withDualVerification(
        (flat) async => ({for (final k in flat.keys) k: '主译'}, <String>[]),
        (flat) async => ({for (final k in flat.keys) k: '次译'}, <String>[]),
      );
      final (out, warnings) = await wrapped({'k': 'Diamond'});
      expect(out['k'], '主译');
      expect(warnings.join(), contains('分歧'));
    });
  });

  group('OpenAiConfig 多 Key', () {
    test('effectiveKeys 池优先，去重去空', () {
      final cfg = OpenAiConfig(
        apiKey: 'primary',
        apiKeys: const ['primary', 'secondary', '', 'third'],
      );
      expect(cfg.effectiveKeys, ['primary', 'secondary', 'third']);
    });

    test('池为空回退单 Key', () {
      final cfg = OpenAiConfig(apiKey: 'only');
      expect(cfg.effectiveKeys, ['only']);
    });

    test('pickApiKey 轮询', () {
      final cfg = OpenAiConfig(
        apiKey: 'a',
        apiKeys: const ['a', 'b', 'c'],
      );
      expect(pickApiKey(cfg, reset: true), 'a');
      expect(pickApiKey(cfg), 'b');
      expect(pickApiKey(cfg), 'c');
      expect(pickApiKey(cfg), 'a');
    });

    test('JSON 往返保留多 Key 与验证模型', () {
      final cfg = OpenAiConfig(
        apiKey: 'a',
        apiKeys: const ['a', 'b'],
        verifyModel: 'gpt-4o',
        verifyApiKey: 'v',
        verifyBaseUrl: 'https://v.example',
      );
      final restored = OpenAiConfig.fromJson(cfg.toJson());
      expect(restored.effectiveKeys, ['a', 'b']);
      expect(restored.verifyModel, 'gpt-4o');
      expect(restored.hasDualVerify, isTrue);
    });
  });
}
