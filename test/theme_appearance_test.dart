import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/ui/theme.dart';

void main() {
  group('界面底色 / 正文色', () {
    test('字符串解析：未知值回退默认，合法值逐项命中', () {
      expect(mcSurfaceToneFromString(null), McSurfaceTone.cool);
      expect(mcSurfaceToneFromString('nonsense'), McSurfaceTone.cool);
      expect(mcSurfaceToneFromString('natural'), McSurfaceTone.natural);
      expect(mcSurfaceToneFromString('cool'), McSurfaceTone.cool);
      expect(mcSurfaceToneFromString('warm'), McSurfaceTone.warm);
      expect(mcSurfaceToneFromString('slate'), McSurfaceTone.slate);
      expect(mcSurfaceToneFromString('eye'), McSurfaceTone.eye);
      expect(mcSurfaceToneFromString('navy'), McSurfaceTone.navy);
      expect(mcSurfaceToneFromString('sand'), McSurfaceTone.sand);
      expect(mcSurfaceToneFromString('custom'), McSurfaceTone.custom);

      expect(mcTextToneFromString(null), McTextTone.auto);
      expect(mcTextToneFromString('nonsense'), McTextTone.auto);
      expect(mcTextToneFromString('auto'), McTextTone.auto);
      expect(mcTextToneFromString('natural'), McTextTone.auto,
          reason: '老配置 natural 应迁移到自动反相');
      expect(mcTextToneFromString('crisp'), McTextTone.crisp);
      expect(mcTextToneFromString('soft'), McTextTone.soft);
      expect(mcTextToneFromString('ink'), McTextTone.ink);
      expect(mcTextToneFromString('navy'), McTextTone.navy);
      expect(mcTextToneFromString('warm'), McTextTone.warm);
      expect(mcTextToneFromString('violet'), McTextTone.violet);
    });

    test('HEX 解析：支持 #RRGGBB / RRGGBB / #RGB，非法值回退 null', () {
      expect(mcParseSurfaceHex('#1A2620'), const Color(0xFF1A2620));
      expect(mcParseSurfaceHex('1A2620'), const Color(0xFF1A2620));
      expect(mcParseSurfaceHex('#abc'), const Color(0xFFAABBCC));
      expect(mcParseSurfaceHex('  #DCE9D9  '), const Color(0xFFDCE9D9));
      for (final bad in ['', '#', '#ZZZZZZ', '#12345', 'nonsense', '#1234567']) {
        expect(mcParseSurfaceHex(bad), isNull, reason: '$bad 应判为非法');
      }
    });

    test('自定义底色：合法 HEX 派生完整中性色，非法 HEX 回退内置色', () {
      for (final b in Brightness.values) {
        final custom = McColors.forAppearance(
          b,
          McAccent.grass,
          McSurfaceTone.custom,
          McTextTone.natural,
          customSurfaceHex: '#1A2620',
        );
        expect(custom.page, const Color(0xFF1A2620));
        expect(custom.card, isNot(custom.page), reason: '卡片色应与页面色有层次');
        expect(custom.line, isNot(custom.page), reason: '边框色应可分辨');
        expect(custom.grass, McColors.forAccent(b, McAccent.grass).grass,
            reason: '自定义底色不应改强调色');

        final bad = McColors.forAppearance(
          b,
          McAccent.grass,
          McSurfaceTone.custom,
          McTextTone.natural,
          customSurfaceHex: 'nonsense',
        );
        final fallback = McColors.forAppearance(
          b,
          McAccent.grass,
          McSurfaceTone.natural,
          McTextTone.natural,
        );
        expect(bad.page, fallback.page, reason: '非法 HEX 应回退原色');
      }
    });

    test('新增固定文字色档位：各档色号互不相同且不碰底色', () {
      for (final b in Brightness.values) {
        final seen = <Color>{};
        for (final t in [
          McTextTone.crisp, McTextTone.soft, McTextTone.ink,
          McTextTone.navy, McTextTone.warm, McTextTone.violet,
        ]) {
          final c = McColors.forAppearance(
            b, McAccent.grass, McSurfaceTone.natural, t);
          expect(seen.add(c.text), isTrue, reason: '$b/$t 色号应唯一');
          expect(c.page, McColors.forAccent(b, McAccent.grass).page,
              reason: '$t 不应改底色');
        }
      }
    });

    test('默认方案外观与历史调色板完全一致（老配置零变化）', () {
      for (final b in Brightness.values) {
        for (final a in McAccent.values) {
          final old = McColors.forAccent(b, a);
          final now = McColors.forAppearance(
            b,
            a,
            McSurfaceTone.natural,
            McTextTone.natural,
          );
          expect(now.page, old.page);
          expect(now.card, old.card);
          expect(now.text, old.text);
          expect(now.grass, old.grass);
          expect(now.diamond, old.diamond);
        }
      }
    });

    test('换界面底色不碰强调色与正文色；换正文色不碰底色与强调色', () {
      for (final b in Brightness.values) {
        final base = McColors.forAppearance(
          b,
          McAccent.grass,
          McSurfaceTone.natural,
          McTextTone.natural,
        );
        for (final s in [
          McSurfaceTone.cool,
          McSurfaceTone.warm,
          McSurfaceTone.slate,
        ]) {
          final c = McColors.forAppearance(
            b,
            McAccent.grass,
            s,
            McTextTone.natural,
          );
          expect(c.page, isNot(base.page), reason: '$s 应换底色');
          // 浅色主题下各方案的卡片色都是纯白（保证内容对比），此处只验深色。
          if (b == Brightness.dark) {
            expect(c.card, isNot(base.card), reason: '$s 应换卡片色');
          }
          expect(c.text, base.text, reason: '$s 不应改正文色');
          expect(c.grass, base.grass, reason: '$s 不应改强调色');
          expect(c.diamond, base.diamond, reason: '$s 不应改辅助色');
        }
        for (final t in [McTextTone.crisp, McTextTone.soft]) {
          final c = McColors.forAppearance(
            b,
            McAccent.grass,
            McSurfaceTone.natural,
            t,
          );
          expect(c.text, isNot(base.text), reason: '$t 应换正文色');
          expect(c.text2, isNot(base.text2), reason: '$t 应换次级文字色');
          expect(c.page, base.page, reason: '$t 不应改底色');
          expect(c.grass, base.grass, reason: '$t 不应改强调色');
        }
      }
    });

    test('auto 档：文字色号与背景逐通道相反，且对比度达标', () {
      for (final b in Brightness.values) {
        for (final s in McSurfaceTone.values) {
          final c = McColors.forAppearance(
            b, McAccent.grass, s, McTextTone.auto);
          final argb = c.page.toARGB32();
          final inverted = Color.fromARGB(
            0xFF,
            0xFF - ((argb >> 16) & 0xFF),
            0xFF - ((argb >> 8) & 0xFF),
            0xFF - (argb & 0xFF),
          );
          expect(
            c.text == inverted ||
                c.text == const Color(0xFFFFFFFF) ||
                c.text == const Color(0xFF101410),
            isTrue,
            reason: '$b/$s 文字色应为底色反相或高对比保护色',
          );
          final lp = c.page.computeLuminance();
          final lt = c.text.computeLuminance();
          final hi = lp > lt ? lp : lt;
          final lo = lp < lt ? lp : lt;
          expect((hi + 0.05) / (lo + 0.05), greaterThanOrEqualTo(4.5),
              reason: '$b/$s 文字与背景对比度应 >= 4.5');
        }
      }
    });

    test('auto 档换底色会换文字色；固定档不受底色影响', () {
      for (final b in Brightness.values) {
        final auto = <Color>[];
        final fixed = <Color>[];
        for (final s in McSurfaceTone.values) {
          // custom 档需显式 HEX，否则与 natural 同色（回退行为）。
          final hex = s == McSurfaceTone.custom ? '#203A2C' : '';
          auto.add(McColors.forAppearance(
            b, McAccent.grass, s, McTextTone.auto,
            customSurfaceHex: hex).text);
          fixed.add(McColors.forAppearance(
            b, McAccent.grass, s, McTextTone.crisp,
            customSurfaceHex: hex).text);
        }
        expect(auto.toSet().length, McSurfaceTone.values.length,
            reason: '$b auto 应随每种底色取不同反相色号');
        expect(fixed.toSet().length, 1,
            reason: '$b 固定档不应随底色变化');
      }
    });

    test('三者可叠加：非默认强调色 + 非默认底色 + 非默认文字色', () {
      final c = McColors.forAppearance(
        Brightness.dark,
        McAccent.purple,
        McSurfaceTone.cool,
        McTextTone.crisp,
      );
      expect(c.grass, McColors.forAccent(Brightness.dark, McAccent.purple).grass);
      expect(c.card, McColors.forAppearance(
        Brightness.dark,
        McAccent.grass,
        McSurfaceTone.cool,
        McTextTone.natural,
      ).card);
      expect(c.text, McColors.forAppearance(
        Brightness.dark,
        McAccent.grass,
        McSurfaceTone.natural,
        McTextTone.crisp,
      ).text);
    });

    testWidgets('buildMcTheme 注入的调色板含底色与文字色覆盖', (tester) async {
      await tester.pumpWidget(MaterialApp(
        theme: buildMcTheme(
          Brightness.light,
          accent: McAccent.blue,
          surface: McSurfaceTone.warm,
          textTone: McTextTone.soft,
        ),
        home: Builder(builder: (context) {
          final c = McColors.of(context);
          final expected = McColors.forAppearance(
            Brightness.light,
            McAccent.blue,
            McSurfaceTone.warm,
            McTextTone.soft,
          );
          expect(c.grass, expected.grass);
          expect(c.card, expected.card);
          expect(c.text, expected.text);
          return const SizedBox();
        }),
      ));
    });
  });
}
