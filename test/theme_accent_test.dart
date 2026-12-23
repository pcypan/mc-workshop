import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/ui/theme.dart';
import 'package:mc_localizer_flutter/ui/widgets.dart';

void main() {
  group('强调色系统', () {
    test('mcAccentFromString 解析全部方案，未知值回退强调蓝', () {
      expect(mcAccentFromString('grass'), McAccent.grass);
      expect(mcAccentFromString('blue'), McAccent.blue);
      expect(mcAccentFromString('purple'), McAccent.purple);
      expect(mcAccentFromString('orange'), McAccent.orange);
      expect(mcAccentFromString('cyan'), McAccent.cyan);
      expect(mcAccentFromString(null), McAccent.blue);
      expect(mcAccentFromString('nonsense'), McAccent.blue);
    });

    test('草绿为默认：forAccent grass 等于基础版', () {
      expect(
        McColors.forAccent(Brightness.dark, McAccent.grass).grass,
        McColors.dark.grass,
      );
      expect(
        McColors.forAccent(Brightness.light, McAccent.grass).grass,
        McColors.light.grass,
      );
    });

    test('非默认强调色只换主色系，中性色保持不变', () {
      for (final brightness in Brightness.values) {
        final base = brightness == Brightness.dark
            ? McColors.dark
            : McColors.light;
        for (final accent in [
          McAccent.blue,
          McAccent.purple,
          McAccent.orange,
          McAccent.cyan,
        ]) {
          final themed = McColors.forAccent(brightness, accent);
          expect(themed.grass, isNot(base.grass), reason: '$accent 主色应不同');
          // 中性色不变，保证对比度稳定。
          expect(themed.page, base.page);
          expect(themed.card, base.card);
          expect(themed.text, base.text);
          expect(themed.line, base.line);
        }
      }
    });

    testWidgets('buildMcTheme 注入强调色扩展，McColors.of 能读到', (tester) async {
      await tester.pumpWidget(MaterialApp(
        theme: buildMcTheme(Brightness.light, accent: McAccent.blue),
        home: Builder(builder: (context) {
          final c = McColors.of(context);
          expect(c.grass, McColors.forAccent(Brightness.light, McAccent.blue).grass);
          return const SizedBox();
        }),
      ));
    });

    testWidgets('未注入扩展的裸主题回退默认绿（兼容旧测试壳）', (tester) async {
      await tester.pumpWidget(MaterialApp(
        theme: ThemeData(brightness: Brightness.light),
        home: Builder(builder: (context) {
          expect(McColors.of(context).grass, McColors.light.grass);
          return const SizedBox();
        }),
      ));
    });

    testWidgets('全部强调色下主题壳都能渲染出可见内容（排除白屏回归）',
        (tester) async {
      for (final accent in McAccent.values) {
        await tester.pumpWidget(MaterialApp(
          theme: buildMcTheme(Brightness.light, accent: accent),
          home: Scaffold(
            body: McPanel(
              title: '面板-$accent',
              child: const Text('内容可见'),
            ),
          ),
        ));
        expect(find.textContaining('面板-'), findsOneWidget);
        expect(find.text('内容可见'), findsOneWidget);
        expect(tester.takeException(), isNull, reason: '$accent 主题渲染异常');
      }
    });
  });
}
