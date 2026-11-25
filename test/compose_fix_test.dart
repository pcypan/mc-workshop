// 拼装层两项修复的回归测试：
//   1. 原文已是中文（无 ASCII 字母）时不得改动一个字符
//   2. 颜色修饰词 + 颜色名 应按规则派生（`Dark Gray` → 深灰色，不是黑暗灰色）
//
// 注意：这里一律用**手写的纯净词表**，不用 getEffectiveGlossary ——
// 后者会并入内置词库（内置已有 `Dark Oak`→深色橡树 等），
// 会让用例验证到内置词条而不是被测规则。
import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/glossary.dart';

/// 跑一次预填，返回 (译文或 null, 是否模糊命中)。
(String?, bool) _run(Map<String, String> g, String en) {
  final (p, _, f) = applyGlossaryFuzzy({'k': en}, g, useFuzzy: true);
  return (p['k'], f.contains('k'));
}

void main() {
  final base = <String, String>{
    'Waystone': '路标石',
    'Dark': '黑暗',
    'Light': '光',
    'Gray': '灰色',
    'Purple': '紫色',
    'Cyan': '青色',
    'Aqua': '水',
    'Oak': '橡木',
    'Iron': '铁',
  };

  group('原文已是中文：一个字符都不能动', () {
    test('中文之间刻意排版的空格保留', () {
      // 国内作者的模组会把中文直接写进 en_us.json。原实现的收尾
      // `_cjkSpaces` 会抹掉这里的双空格，把「紫苑  衣袍」变成「紫苑衣袍」。
      const en = '南疆服饰.紫苑  衣袍';
      final (zh, fuzzy) = _run(base, en);
      expect(zh, en);
      expect(fuzzy, isFalse); // 不算模糊命中
    });

    test('半角冒号与数字原样保留', () {
      const en = '价格:1840块元石';
      expect(_run(base, en).$1, en);
    });

    test('纯中文句子原样保留', () {
      const en = '纯中文没有任何英文';
      expect(_run(base, en).$1, en);
    });

    test('日文/俄文（无 ASCII 字母）原样保留', () {
      const ja = 'こんにちは世界';
      const ru = 'Привет мир';
      expect(_run(base, ja).$1, ja);
      expect(_run(base, ru).$1, ru);
    });

    test('含 ASCII 字母时不走这条豁免，照常替换', () {
      // 这条豁免只针对「完全没有 ASCII 字母」的文本。
      // 替换后中文之间的空格按既有规则合并（`铁 工作台` → `铁工作台`）。
      final (zh, fuzzy) = _run(base, 'Dark 洞窟');
      expect(zh, '黑暗洞窟');
      expect(fuzzy, isTrue);
    });

    test('空串 / 纯空白不预填（不能产出空译文）', () {
      final (p, _, _) = applyGlossaryFuzzy(
        {'a': '', 'b': '   ', 'c': '\n'},
        base,
        useFuzzy: true,
      );
      expect(p, isEmpty);
    });

    test('纯数字/符号原样预填（无需翻译）', () {
      expect(_run(base, '123').$1, '123');
    });
  });

  group('颜色修饰派生', () {
    test('Dark + 颜色 → 深', () {
      expect(_run(base, 'Dark Gray').$1, '深灰色');
      expect(_run(base, 'Dark Purple').$1, '深紫色');
    });

    test('Light + 颜色 → 浅', () {
      expect(_run(base, 'Light Purple').$1, '浅紫色');
    });

    test('Aqua 作颜色名译「青色」而非通用义「水」', () {
      expect(base['Aqua'], '水'); // 通用语境仍是水
      expect(_run(base, 'Dark Aqua').$1, '深青色');
    });

    test('句中大小写形态同样命中派生', () {
      // 模组文本里多是 `dark gray` 这种句中形态（小写、非句首）。
      // 派生词条同时进大小写不敏感桶，所以能命中。
      expect(_run(base, 'dark gray').$1, '深灰色');
      // 整句仍含未覆盖的英文（`a`、`block`）时，覆盖度判据会把整条拦下：
      // 预填不具备翻译能力，拼不完整的句子一律退回引擎。
      expect(_run(base, 'a dark gray block').$1, isNull);
    });

    test('词库已有的官方短语不被派生顶掉', () {
      final g = <String, String>{
        'Light': '光',
        'Blue': '蓝色',
        'Light Blue': '淡蓝色', // 官方译名
      };
      expect(_run(g, 'Light Blue').$1, '淡蓝色'); // 不是「浅蓝色」
    });

    test('Dark 后面不是颜色词时保持原译法', () {
      // `Dark Oak` 不在颜色表里，不该被派生成「深橡木」
      expect(_run(base, 'Dark Oak').$1, '黑暗橡木');
    });

    test('Darkness / Light Updates 这类词不被词首子串误伤', () {
      final g = <String, String>{
        'Dark': '黑暗',
        'Darkness': '黑暗',
        'Light': '光',
        'Fog': '雾',
        'Updates': '更新',
      };
      expect(_run(g, 'Darkness Fog').$1, '黑暗雾');
      expect(_run(g, 'Light Updates').$1, '光更新');
    });

    test('词库显式指定的组合压过派生', () {
      final g = <String, String>{
        'Dark': '黑暗',
        'Gray': '灰色',
        'Dark Gray': '暗灰色',
      };
      expect(_run(g, 'Dark Gray').$1, '暗灰色');
    });

    test('缺少颜色词条时不派生，产物含残留英文即被拦下', () {
      final g = <String, String>{'Dark': '黑暗'};
      // `Dark` 派生需要 `Chartreuse` 的译名；拿不到就只能拼出半截中文，
      // 覆盖度判据拦下它，退回引擎。
      final (zh, _) = _run(g, 'Dark Chartreuse');
      expect(zh, isNull);
    });
  });
}
