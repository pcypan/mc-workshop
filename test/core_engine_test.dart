// 核心引擎综合测试：语言解析 / 占位符 / 术语表 / 离线 / 质量检查 / 深度扫描。
import 'dart:convert';
import 'dart:io';

import 'package:mc_localizer_flutter/core/deep_scan.dart';
import 'package:mc_localizer_flutter/core/engines.dart';
import 'package:mc_localizer_flutter/core/glossary.dart';
import 'package:mc_localizer_flutter/core/lang_parser.dart';
import 'package:mc_localizer_flutter/core/offline.dart';
import 'package:mc_localizer_flutter/core/placeholders.dart';
import 'package:mc_localizer_flutter/core/quality.dart';
import 'package:test/test.dart';

void main() {
  group('flattenJson / unflattenJson', () {
    test('嵌套 JSON 展平为扁平键', () {
      final obj = {
        'a': {'b': 'hello', 'c': 42, 'd': true},
        'e': 'world',
      };
      final flat = flattenJson(obj);
      expect(flat['a.b'], 'hello');
      expect(flat['a.c'], '42'); // 数字转字符串
      expect(flat['a.d'], 'true'); // 布尔转字符串
      expect(flat['e'], 'world');
    });

    test('unflattenJson 重建嵌套结构', () {
      final back = unflattenJson({'a.b': 'hello', 'a.c': '42', 'e': 'world'});
      expect(back['a'], {'b': 'hello', 'c': '42'});
      expect(back['e'], 'world');
    });

    test('unflattenJson 键含点号会按嵌套拆分（已知行为）', () {
      // 注意：这是当前实现的行为，语言文件键通常不含点号拆分歧义。
      final back = unflattenJson({'key.with.dot': 'v'});
      final nested = back['key'] as Map<String, Object?>;
      final sub = nested['with'] as Map<String, Object?>;
      expect(sub['dot'], 'v');
    });
  });

  group('parseLangBytes / serializeLangZh', () {
    test('解析 JSON 语言文件', () {
      final data = utf8.encode('{"a.b":"你好","title":"Test","n":3}');
      final parsed = parseLangBytes(data, true);
      expect(parsed.flat['title'], 'Test');
      expect(parsed.flat['n'], '3');
      expect(parsed.meta.type, 'json');
    });

    test('解析 .lang 键值对并保留顺序', () {
      final data = utf8.encode('a=one\nb=two\n');
      final parsed = parseLangBytes(data, false);
      expect(parsed.flat['a'], 'one');
      expect(parsed.flat['b'], 'two');
      expect(parsed.meta.order, ['a', 'b']);
      expect(parsed.meta.type, 'lang');
    });

    test('serializeLangZh 合并译文输出 JSON（源无 BOM → 产物无 BOM）', () {
      final flat = <String, String>{'a.b': 'en', 'title': 'en2'};
      final bytes = serializeLangZh(
        flat,
        LangMeta(type: 'json', nested: true),
        {'a.b': '中文'},
      );
      // 源文件无 BOM → 产物不带 BOM（修复旧版无条件加 BOM 的污染）
      expect(bytes.length >= 3 ? bytes.sublist(0, 3) : bytes, isNot([0xEF, 0xBB, 0xBF]));
      final text = utf8.decode(bytes);
      // 未翻译键不能用英文原文占满高优先级 zh_cn 文件；否则会挡住整合包/
      // I18n/Mod 内置资源包中已有的中文译名。缺失键由 MC 自行回退。
      expect(text, contains('中文'));
      expect(text, isNot(contains('en2')));
    });

    test('serializeLangZh 源带 BOM → 产物带 BOM', () {
      final flat = <String, String>{'a.b': 'en'};
      final bytes = serializeLangZh(
        flat,
        LangMeta(type: 'json', nested: false, bom: true),
        {'a.b': '中文'},
      );
      expect(bytes.sublist(0, 3), [0xEF, 0xBB, 0xBF]);
      final text = utf8.decode(bytes.sublist(3));
      expect(text, contains('中文'));
    });

    test('serializeLangZh .lang 首键不带 BOM 污染', () {
      final flat = <String, String>{'item.a.name': 'Item A', 'item.b.name': 'Item B'};
      final bytes = serializeLangZh(
        flat,
        LangMeta(type: 'lang', order: ['item.a.name', 'item.b.name']),
        {'item.a.name': '物品甲'},
      );
      final text = utf8.decode(bytes);
      expect(text.startsWith('\ufeff'), isFalse, reason: '.lang 首键不应粘 BOM');
      expect(text.startsWith('item.a.name=物品甲'), isTrue);
      expect(text, isNot(contains('item.b.name=')), reason: '未翻译键不应写入英文占坑');
    });

    test('serializeLangZh .lang 译文含换行不得长出伪条目', () {
      // 攻击场景：翻译引擎返回的译文里带 \n + 另一条 key=value。
      // 旧实现直接拼接，会让产物语言文件凭空多出一条（绕过 batch 键集约束）。
      final flat = <String, String>{'item.a.name': 'Item A', 'item.b.name': 'Item B'};
      final bytes = serializeLangZh(
        flat,
        LangMeta(type: 'lang', order: ['item.a.name', 'item.b.name']),
        {'item.a.name': '物品甲\nitem.b.name=被篡改的文本'},
      );
      final text = utf8.decode(bytes);
      final lines = text.split('\n').where((l) => l.trim().isNotEmpty).toList();

      expect(lines.length, 1, reason: '未翻译的 b 键不占坑，a 的换行被压平后只剩一行。实际：${text.replaceAll('\n', r'\n')}');
      // 注：换行被压成空格后，注入串会作为「同一行内的文本」残留，
      // 这是预期的（译文内容本身不该被删）。真正的安全属性是：
      // 它不再占据独立行、不再成为一条 key=value，因此下面按「行使」断言。
      final hasPseudoLine = lines.any((l) => l.trimLeft().startsWith('item.b.name=') && l.contains('被篡改的文本'));
      expect(hasPseudoLine, isFalse, reason: '不得出现独立的伪条目行');
      expect(text, isNot(contains('item.b.name=Item B')), reason: '未翻译键不应以英文原文覆盖更低优先级中文包');

      // 解析回来时未输出的 b 键不存在；游戏会按资源包层级继续回退。
      final parsed = parseLangBytes(bytes, false);
      expect(parsed.flat.containsKey('item.b.name'), isFalse);
    });
  });

  group('splitLongText（MyMemory 长文本分段）', () {
    test('短文本原样返回', () {
      expect(splitLongText('hello', 20), ['hello']);
    });

    test('恰好等于上限不分段', () {
      expect(splitLongText('A' * 20, 20), ['A' * 20]);
    });

    test('超长文本按句切段，每段不超上限', () {
      final text = 'First sentence here. Second sentence here. Third one.';
      final segs = splitLongText(text, 20);
      expect(segs.length, greaterThan(1));
      for (final s in segs) {
        // 边界切在句读后，允许最多 +60 保护余量（实现为 maxLen+60）
        expect(s.runes.length, lessThanOrEqualTo(20 + 60));
      }
      // 拼接后内容与原文完全一致（连续切分不丢字）
      expect(segs.join(''), text);
    });

    test('无句子边界的超长文本按长度硬切', () {
      final text = 'A' * 100;
      final segs = splitLongText(text, 20);
      expect(segs.length, 5);
      expect(segs.every((s) => s.runes.length <= 22), isTrue); // 兜底允许略超
    });

    test('中文句读也是边界', () {
      final text = '第一句。第二句！第三句？';
      final segs = splitLongText(text, 5);
      expect(segs.length, greaterThan(1));
      expect(segs.every((s) => s.runes.length <= 6), isTrue);
    });

    test('emoji 代理对不拆散', () {
      final text = '😀😀😀😀😀😀😀😀😀😀'; // 20 个 emoji
      final segs = splitLongText(text, 10);
      for (final s in segs) {
        final runes = s.runes.toList();
        expect(runes.any((r) => r >= 0xD800 && r <= 0xDBFF), isFalse);
      }
      expect(segs.join(''), text);
    });
  });

  group('placeholders', () {
    test('countPlaceholders 统计各类占位符', () {
      expect(countPlaceholders('%s 来了'), 1);
      expect(countPlaceholders(r'%1$s 和 %2$s'), 2);
      expect(countPlaceholders(r'%1$s of %2$s'), 2);
      expect(countPlaceholders('§a红字'), 1);
      expect(countPlaceholders('{0} 号玩家'), 1);
      expect(countPlaceholders('{player} 加入了'), 1);
      expect(countPlaceholders('普通文本'), 0);
    });

    test('checkTranslationKeepsPlaceholders 保留检查', () {
      expect(checkTranslationKeepsPlaceholders(r'%s 死了', r'我 %s 死了'), isEmpty);
      expect(checkTranslationKeepsPlaceholders(r'%s 死了', r'死了'), [r'缺少 %s']);
      expect(checkTranslationKeepsPlaceholders(r'%1$s 个', r'个'), [r'缺少 %1$s']);
    });

    test('checkTranslationKeepsPlaceholders 拒绝译文凭空新增占位符', () {
      // 原文无占位符时，译文不得插入 %s/%d/§x（旧实现会直接放行）
      expect(checkTranslationKeepsPlaceholders('Hello', '你好 %s'), isNotEmpty);
      expect(checkTranslationKeepsPlaceholders('Hello', '抵抗 %d'), isNotEmpty);
      expect(checkTranslationKeepsPlaceholders('Hello', '§c伪装原文'), isNotEmpty);
      expect(checkTranslationKeepsPlaceholders('Hello', '你好 {0}'), isNotEmpty);
      // 原文本就没有占位符、译文也没有，应当通过
      expect(checkTranslationKeepsPlaceholders('100%', '100% 完成'), isEmpty);
    });

    test('checkTranslationKeepsPlaceholders 拒绝占位符数量不一致', () {
      // 原文两个 %s、译文只剩一个（旧实现用 Set 折叠，查不出来）
      expect(checkTranslationKeepsPlaceholders('Use %s on %s', '在%s上使用'), isNotEmpty);
      // 数量一致则通过
      expect(checkTranslationKeepsPlaceholders('Use %s on %s', '在%s上使用%s'), isEmpty);
    });

    test('hasCjk 判断中日韩', () {
      expect(hasCjk('你好'), isTrue);
      expect(hasCjk('こんにちは'), isTrue);
      expect(hasCjk('Hello'), isFalse);
    });
  });

  group('glossary', () {
    test('精确匹配预填', () {
      final (prefilled, remaining, _) = applyGlossaryFuzzy(
        {'minecraft.diamond': 'Diamond', 'minecraft.stone': 'Stone'},
        {'Diamond': '钻石'},
        useFuzzy: false,
      );
      expect(prefilled['minecraft.diamond'], '钻石');
      expect(remaining.containsKey('minecraft.diamond'), isFalse);
      expect(remaining.containsKey('minecraft.stone'), isTrue);
    });

    test('模糊匹配（子短语替换）', () {
      final (prefilled, _, _) = applyGlossaryFuzzy(
        {'item.iron_ingot': 'Iron Ingot'},
        {'Iron Ingot': '铁锭'},
        useFuzzy: true,
      );
      expect(prefilled['item.iron_ingot'], '铁锭');
    });

    test('mergeTranslationsIntoGlossary 回填译文', () {
      // (glossary, flat, translations)：flat 的英文值在 translations 有中文则回填
      final merged = mergeTranslationsIntoGlossary(
        const {},
        const {'item.diamond': 'Diamond'},
        const {'item.diamond': '钻石'},
      );
      expect(merged['Diamond'], '钻石');
    });

    test('mergeTranslationsIntoGlossary 只返回 delta：不含内置底子、不覆盖已有', () {
      // 底子里已有的词（内置或用户手改）不会被带进结果，也不被覆盖；
      // 结果只包含本次新学到的词条。
      final delta = mergeTranslationsIntoGlossary(
        const {'Diamond': '钻石（底子）', 'Stone': '石头'},
        const {
          'a': 'Diamond',
          'b': 'Stone',
          'c': 'Iron Ingot',
        },
        const {
          'a': '钻石',
          'b': '石头',
          'c': '铁锭',
        },
      );
      expect(delta.containsKey('Diamond'), isFalse); // 底子已有，跳过
      expect(delta.containsKey('Stone'), isFalse); // 底子已有，跳过
      expect(delta['Iron Ingot'], '铁锭'); // 仅新增
      expect(delta.length, 1); // 不含底子本身（不会灌入内置词库）
    });
  });

  group('offline', () {
    late Directory tmp;
    setUp(() => tmp = Directory.systemTemp.createTempSync('offline_test'));
    tearDown(() => tmp.deleteSync(recursive: true));

    test('导出导入往返（未翻译回退原文）', () {
      final flat = {'a': 'one', 'b': 'two'};
      final path = '${tmp.path}${Platform.pathSeparator}out.json';
      exportOffline(flat, path);
      final imported = importOffline(path);
      // 空 zh 自动回退为 en
      expect(imported['a'], 'one');
    });

    test('导出时传入已有译文', () {
      final flat = {'a': 'one'};
      final path = '${tmp.path}${Platform.pathSeparator}out2.json';
      exportOffline(flat, path, translations: {'a': '一'});
      final imported = importOffline(path);
      expect(imported['a'], '一');
    });

    test('导入已有翻译', () {
      final path = '${tmp.path}${Platform.pathSeparator}in.json';
      File(path).writeAsStringSync('{"a":{"en":"one","zh":"一"}}');
      final imported = importOffline(path);
      expect(imported['a'], '一');
    });

    test('导入损坏文件报错', () {
      final path = '${tmp.path}${Platform.pathSeparator}bad.json';
      File(path).writeAsStringSync('{bad');
      expect(() => importOffline(path), throwsException);
    });
  });

  group('quality', () {
    test('空译文报警告', () {
      final report = checkQuality({'a': 'hello'}, {'a': ''});
      expect(report.issues.any((i) => i.type == 'empty'), isTrue);
      expect(report.summary.coverage, 0);
    });

    test('占位符缺失报 error', () {
      final report = checkQuality({'a': '%s died'}, {'a': '死了'});
      expect(report.issues.any((i) => i.type == 'placeholder_missing'), isTrue);
    });

    test('正常翻译通过且覆盖率 100%', () {
      final report = checkQuality({'a': 'hello'}, {'a': '你好'});
      expect(report.summary.coverage, 100);
      expect(report.issues.any((i) => i.type == 'empty'), isFalse);
    });

    test('生成报告 HTML', () {
      final report = checkQuality({'a': 'hello'}, {'a': '你好'});
      final html = buildReportHtml(
        'Test Mod',
        {'a': 'hello'},
        {'a': '你好'},
        qc: report,
      );
      expect(html, contains('Test Mod'));
      expect(html, contains('<!DOCTYPE html>'));
    });
  });

  group('deep_scan', () {
    test('非 jar 路径返回 ok=false', () async {
      // 不存在的文件：返回 ok=false 而非抛异常
      final result = await deepScanJar(
        '/no/such/file.jar',
        (flat) async => (flat, <String>[]),
      );
      expect(result.ok, isFalse);
    });

    test('loader 检测失败路径返回 loader=None', () {
      final info = detectLoader('/no/such/file.jar');
      expect(info, isA<LoaderInfo>());
    });
  });

  group('免费额度耗尽指引', () {
    test('包含解决方案的关键信息', () {
      expect(quotaExceededHint, contains('设置页'));
      expect(quotaExceededHint, contains('邮箱'));
      expect(quotaExceededHint, contains('50,000'));
      expect(quotaExceededHint, contains('5,000'));
      expect(quotaExceededHint, contains('保留英文'));
    });
  });
}
