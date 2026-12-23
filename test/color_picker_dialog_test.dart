/// 可视化拾色器测试：HSV↔RGB↔HEX 转换、预置色、弹窗交互。
library;

import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/ui/color_picker_dialog.dart';
import 'package:mc_localizer_flutter/ui/theme.dart';

void main() {
  group('颜色转换纯函数', () {
    test('HSV → RGB → HSV 往返保持色相/饱和度/明度', () {
      for (final c in [
        const Color(0xFFFF0000),
        const Color(0xFF4C8A2B),
        const Color(0xFF1A2126),
        const Color(0xFFFFFFFF),
        const Color(0xFF000000),
        const Color(0xFF808080),
      ]) {
        final hsv = mcRgbToHsv(c);
        final back = mcHsvToColor(hsv.h, hsv.s, hsv.v);
        // 灰度色色相无意义，只比 RGB 本身。
        expect(back.toARGB32() & 0xFFFFFF, c.toARGB32() & 0xFFFFFF,
            reason: '${c.toARGB32().toRadixString(16)} 往返应无损');
      }
    });

    test('mcColorToHex 输出大写、补零、丢弃 alpha', () {
      expect(mcColorToHex(const Color(0xFFFFFFFF)), '#FFFFFF');
      expect(mcColorToHex(const Color(0xFF0A0B0C)), '#0A0B0C');
      expect(mcColorToHex(const Color(0x80DCE9D9)), '#DCE9D9');
      expect(mcColorToHex(const Color(0xFF4C8A2B)), '#4C8A2B');
    });

    test('HSV 越界入参被钳制', () {
      expect(mcHsvToColor(-10, -1, -1), const Color(0xFF000000));
      expect(mcHsvToColor(400, 2, 2), const Color(0xFFFF0000));
      expect(mcHsvToColor(120, 1, 1), const Color(0xFF00FF00));
    });

    test('预置色合法且互不重复', () {
      expect(kColorPickerPresets.length, greaterThan(5));
      final hexes = kColorPickerPresets.map(mcColorToHex).toList();
      expect(hexes.toSet().length, hexes.length, reason: '预置色不应重复');
      for (final c in kColorPickerPresets) {
        expect(mcParseSurfaceHex(mcColorToHex(c)), c,
            reason: '${mcColorToHex(c)} 应能被现有 HEX 解析器识别');
      }
    });
  });

  Future<Completer<Color?>> openPicker(
    WidgetTester tester, {
    Color initial = const Color(0xFFFFFFFF),
  }) async {
    final completer = Completer<Color?>();
    await tester.pumpWidget(MaterialApp(
      theme: ThemeData(brightness: Brightness.dark),
      home: Scaffold(
        body: Builder(
          builder: (context) => ElevatedButton(
            key: const Key('open_picker'),
            onPressed: () async {
              final result = await ColorPickerDialog.show(
                context,
                initialColor: initial,
                title: '选择界面底色',
              );
              if (!completer.isCompleted) completer.complete(result);
            },
            child: const Text('打开'),
          ),
        ),
      ),
    ));
    await tester.tap(find.byKey(const Key('open_picker')));
    await tester.pumpAndSettle();
    return completer;
  }

  testWidgets('弹窗渲染标题、HEX 输入、预置色与确认按钮', (tester) async {
    await openPicker(tester, initial: const Color(0xFF1A2126));
    expect(find.text('选择界面底色'), findsOneWidget);
    expect(find.byKey(const Key('color_picker_dialog')), findsOneWidget);
    expect(find.byKey(const Key('color_picker_hex')), findsOneWidget);
    expect(find.byKey(const Key('color_picker_confirm')), findsOneWidget);
    expect(find.text('预置颜色'), findsOneWidget);
    final tf = tester.widget<TextField>(find.byKey(const Key('color_picker_hex')));
    expect(tf.controller!.text, '#1A2126', reason: '初始色应回填到 HEX 框');
  });

  testWidgets('点击预置色更新 HEX，确认后返回该颜色', (tester) async {
    final completer = await openPicker(tester);
    await tester.tap(find.byKey(const Key('color_picker_preset_#1A2126')));
    await tester.pump();
    final tf = tester.widget<TextField>(find.byKey(const Key('color_picker_hex')));
    expect(tf.controller!.text, '#1A2126');
    await tester.tap(find.byKey(const Key('color_picker_confirm')));
    await tester.pumpAndSettle();
    expect(await completer.future, const Color(0xFF1A2126));
  });

  testWidgets('手动输入 HEX 后确认返回输入色', (tester) async {
    final completer = await openPicker(tester);
    await tester.enterText(find.byKey(const Key('color_picker_hex')), '#DCE9D9');
    await tester.pump();
    await tester.tap(find.byKey(const Key('color_picker_confirm')));
    await tester.pumpAndSettle();
    expect(await completer.future, const Color(0xFFDCE9D9));
  });

  testWidgets('取消返回 null', (tester) async {
    final completer = await openPicker(tester);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(await completer.future, isNull);
  });
}
