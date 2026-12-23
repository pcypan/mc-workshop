/// 二期 + 四期 UI 接线回归：笔刷高级面板、渐变工具、跨面续笔开关、整图换色系。
library;

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/ui/manual_skin_painter_page.dart';

void main() {
  Future<void> pumpManual(WidgetTester tester) async {
    await tester.binding.setSurfaceSize(const Size(1200, 1100));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(const MaterialApp(home: ManualSkinPainterPage()));
    await tester.pumpAndSettle();
  }

  testWidgets('四期：笔刷高级面板默认折叠，展开后可选形状/不透明度/抖动', (tester) async {
    await pumpManual(tester);
    expect(find.byKey(const Key('manual_brush_adv_toggle')), findsOneWidget);
    // 默认折叠：不占工具栏高度（避免把部件货架顶出首屏）。
    expect(find.byKey(const Key('manual_shape_square')), findsNothing);
    expect(find.byKey(const Key('manual_brush_opacity')), findsNothing);

    await tester.ensureVisible(find.byKey(const Key('manual_brush_adv_toggle')));
    await tester.tap(find.byKey(const Key('manual_brush_adv_toggle')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('manual_brush_adv_panel')), findsOneWidget);
    for (final s in ['square', 'circle', 'cross']) {
      expect(find.byKey(Key('manual_shape_$s')), findsOneWidget);
    }
    expect(find.byKey(const Key('manual_brush_opacity')), findsOneWidget);
    expect(find.byKey(const Key('manual_dither_none')), findsOneWidget);
    expect(find.byKey(const Key('manual_dither_checker')), findsOneWidget);
    expect(find.byKey(const Key('manual_dither_bayer')), findsOneWidget);
    // 未开抖动时不显示密度滑块
    expect(find.byKey(const Key('manual_dither_density')), findsNothing);

    await tester.tap(find.byKey(const Key('manual_shape_circle')));
    await tester.pumpAndSettle();
    expect(
      tester.widget<ChoiceChip>(find.byKey(const Key('manual_shape_circle'))).selected,
      isTrue,
    );
    await tester.tap(find.byKey(const Key('manual_dither_checker')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('manual_dither_density')), findsOneWidget);

    // 换到填充工具：面板自动隐藏（不适用于该工具）。
    await tester.ensureVisible(find.byKey(const Key('manual_tool_fill')));
    await tester.tap(find.byKey(const Key('manual_tool_fill')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('manual_brush_adv_panel')), findsNothing);
  });

  testWidgets('四期：渐变工具展示线性/径向/限定主色板，点画布落笔后出现历史与撤销', (tester) async {
    await pumpManual(tester);
    await tester.ensureVisible(find.byKey(const Key('manual_tool_gradient')));
    await tester.tap(find.byKey(const Key('manual_tool_gradient')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('manual_gradient_linear')), findsOneWidget);
    expect(find.byKey(const Key('manual_gradient_radial')), findsOneWidget);
    expect(find.byKey(const Key('manual_gradient_palette')), findsOneWidget);
    await tester.tap(find.byKey(const Key('manual_gradient_radial')));
    await tester.pumpAndSettle();
    expect(
      tester.widget<ChoiceChip>(find.byKey(const Key('manual_gradient_radial'))).selected,
      isTrue,
    );

    await tester.ensureVisible(find.byKey(const Key('manual_canvas')));
    await tester.pumpAndSettle();
    final rect = tester.getRect(find.byKey(const Key('manual_canvas')));
    // 拖动要超过 pan 识别器的 slop 才会触发 onPanStart（渐变在起笔时落一次）。
    await tester.dragFrom(rect.center, const Offset(60, 0));
    await tester.pump(const Duration(milliseconds: 200));
    await tester.pumpAndSettle();
    expect(find.textContaining('渐变'), findsWidgets);
    final undo =
        tester.widget<IconButton>(find.byKey(const Key('manual_undo_appbar')));
    expect(undo.onPressed, isNotNull);
    expect(tester.takeException(), isNull);
  });

  testWidgets('二期：跨面续笔开关与整图换色系按钮齐备', (tester) async {
    await pumpManual(tester);
    expect(find.byKey(const Key('manual_quick_recolor')), findsOneWidget);
    await tester.ensureVisible(find.byKey(const Key('manual_cross_face')));
    await tester.pumpAndSettle();
    final chip = find.byKey(const Key('manual_cross_face'));
    expect(tester.widget<FilterChip>(chip).selected, isTrue);
    await tester.tap(chip);
    await tester.pumpAndSettle();
    expect(tester.widget<FilterChip>(chip).selected, isFalse);
    expect(tester.takeException(), isNull);
  });
}