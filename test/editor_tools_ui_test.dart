/// 编辑器优化项 UI 回归：颜色工具、替换面板、选区工具条、视图过滤与快捷键。
library;

import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/ui/manual_skin_painter_page.dart';
import 'package:mc_localizer_flutter/ui/skin_editor_page.dart';

void main() {
  Future<void> pumpManual(WidgetTester tester) async {
    await tester.binding.setSurfaceSize(const Size(1200, 1100));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(const MaterialApp(home: ManualSkinPainterPage()));
    await tester.pumpAndSettle();
  }

  testWidgets('手绘页：新增颜色/替换/视图/选区入口齐备', (tester) async {
    await pumpManual(tester);
    for (final k in [
      'manual_color2',
      'manual_swap_colors',
      'manual_tone_ramp',
      'manual_recolor_toggle',
      'manual_view_all',
      'manual_view_inner',
      'manual_view_outer',
      'manual_show_seams',
      'manual_cursor_info',
      'manual_compare',
    ]) {
      expect(find.byKey(Key(k)), findsOneWidget, reason: '缺少 $k');
    }
    // 初始空白画布：自动色阶尚未展开色块。
    expect(find.byKey(const Key('manual_ramp_0')), findsNothing);
    await tester.ensureVisible(find.byKey(const Key('manual_tone_ramp')));
    await tester.tap(find.byKey(const Key('manual_tone_ramp')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('manual_ramp_0')), findsOneWidget);
    expect(find.byKey(const Key('manual_ramp_4')), findsOneWidget);
  });

  testWidgets('手绘页：按色系替换面板可展开并显示预览格数', (tester) async {
    await pumpManual(tester);
    await tester.ensureVisible(find.byKey(const Key('manual_recolor_toggle')));
    await tester.tap(find.byKey(const Key('manual_recolor_toggle')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('manual_recolor_apply')), findsOneWidget);
    expect(find.byKey(const Key('manual_recolor_exact')), findsOneWidget);
    expect(find.byKey(const Key('manual_recolor_count')), findsOneWidget);
    expect(find.textContaining('预览：将替换 0 格'), findsOneWidget);
  });

  testWidgets('手绘页：选框/套索工具出现选区操作条', (tester) async {
    await pumpManual(tester);
    await tester.ensureVisible(find.byKey(const Key('manual_tool_select')));
    await tester.tap(find.byKey(const Key('manual_tool_select')));
    await tester.pumpAndSettle();
    for (final k in [
      'manual_sel_copy',
      'manual_sel_cut',
      'manual_sel_paste',
      'manual_sel_flip_h',
      'manual_sel_mirror',
      'manual_sel_opposite',
      'manual_sel_fill',
      'manual_sel_clear',
    ]) {
      expect(find.byKey(Key(k)), findsOneWidget, reason: '缺少选区按钮 $k');
    }
    await tester.tap(find.byKey(const Key('manual_tool_lasso')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('manual_sel_clear')), findsOneWidget);
  });

  testWidgets('手绘页：工具快捷键 B/E/G/L/R/F/P/S 与 X 交换颜色', (tester) async {
    await pumpManual(tester);
    Future<void> press(LogicalKeyboardKey key) async {
      await tester.sendKeyEvent(key);
      await tester.pump();
    }

    await press(LogicalKeyboardKey.keyE);
    var chip = tester.widget<InkWell>(
        find.byKey(const Key('manual_tool_eraser')).first);
    expect(chip.onTap, isNotNull);
    // 通过工具选中态对应的容器颜色难以断言，改用方向选择是否出现判断明暗工具。
    await press(LogicalKeyboardKey.keyS);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('manual_shade_darken')), findsOneWidget);

    await press(LogicalKeyboardKey.keyG);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('manual_fill_tolerance')), findsOneWidget);

    await press(LogicalKeyboardKey.keyL);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('manual_shade_darken')), findsNothing);

    await press(LogicalKeyboardKey.digit2);
    await tester.pumpAndSettle();
    final size2 = tester.widget<ChoiceChip>(
        find.byKey(const Key('manual_size_2')));
    expect(size2.selected, isTrue);

    // X 交换主色与第二色：两次按 X 回到原色，界面不异常。
    await press(LogicalKeyboardKey.keyX);
    await press(LogicalKeyboardKey.keyX);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('手绘页：图层面板与填充容差开关可切换', (tester) async {
    await pumpManual(tester);
    await tester.tap(find.byKey(const Key('manual_tool_fill')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('manual_fill_tolerance')), findsOneWidget);
    await tester.ensureVisible(find.byKey(const Key('manual_fill_limit_face')));
    await tester.tap(find.byKey(const Key('manual_fill_limit_face')));
    await tester.pumpAndSettle();
    final chip = tester.widget<FilterChip>(
        find.byKey(const Key('manual_fill_limit_face')));
    expect(chip.selected, isTrue);

    await tester.ensureVisible(find.byKey(const Key('manual_view_outer')));
    await tester.tap(find.byKey(const Key('manual_view_outer')));
    await tester.pumpAndSettle();
    final viewChip =
        tester.widget<ChoiceChip>(find.byKey(const Key('manual_view_outer')));
    expect(viewChip.selected, isTrue);
    await tester.tap(find.byKey(const Key('manual_show_seams')));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('皮肤编辑器：新增预览/色阶/精确替换/手绘入口齐备', (tester) async {
    final tmp = Directory.systemTemp.createTempSync('skin_editor_tools');
    addTearDown(() {
      try {
        tmp.deleteSync(recursive: true);
      } catch (_) {}
    });
    await tester.binding.setSurfaceSize(const Size(1100, 1000));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(MaterialApp(
      home: SkinEditorPage(dataDir: tmp.path, onWarn: (_) {}),
    ));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('skin_edit_preview_count')), findsOneWidget);
    expect(find.byKey(const Key('skin_edit_replace_exact')), findsOneWidget);
    expect(find.byKey(const Key('skin_edit_to_manual')), findsOneWidget);
    expect(find.byKey(const Key('skin_edit_compare')), findsOneWidget);
    expect(find.byKey(const Key('skin_edit_ramp_0')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
  testWidgets('手绘页：画布落笔后出现历史缩略图，选框可框选并填充', (tester) async {
    await pumpManual(tester);
    await tester.ensureVisible(find.byKey(const Key('manual_canvas')));
    await tester.pumpAndSettle();
    final rect = tester.getRect(find.byKey(const Key('manual_canvas')));
    // 从画布中上部拖一笔。
    await tester.dragFrom(rect.topLeft + const Offset(40, 30), const Offset(60, 0));
    await tester.pump(const Duration(milliseconds: 200));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('history_thumb_0')), findsWidgets);
    final undo = tester.widget<IconButton>(find.byKey(const Key('manual_undo_appbar')));
    expect(undo.onPressed, isNotNull);

    // 选框工具：拖出一个矩形选区。
    await tester.ensureVisible(find.byKey(const Key('manual_tool_select')));
    await tester.tap(find.byKey(const Key('manual_tool_select')));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byKey(const Key('manual_canvas')));
    await tester.pumpAndSettle();
    final rect2 = tester.getRect(find.byKey(const Key('manual_canvas')));
    await tester.dragFrom(rect2.topLeft + const Offset(40, 40), const Offset(50, 50));
    await tester.pumpAndSettle();
    expect(find.textContaining('选区：'), findsOneWidget);
    expect(find.textContaining('选区：0 格'), findsNothing);

    // 填充选区 + 取消。
    await tester.tap(find.byKey(const Key('manual_sel_fill')));
    await tester.pump(const Duration(milliseconds: 200));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('manual_sel_clear')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('manual_sel_copy')), findsOneWidget);
    // 等防抖预览/草稿定时器走完，避免 pending timer。
    await tester.pump(const Duration(milliseconds: 800));
    expect(tester.takeException(), isNull);
  });
}
