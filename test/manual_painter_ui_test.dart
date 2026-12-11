/// 手绘器 UI 回归：工具齐备、镜像开关、撤销重做、调色板。
///
/// 算法本身的正确性在 `manual_paint_ops_test.dart` 里测；这里只锁定
/// 「界面上确实有这些入口、点了状态会变」——避免重构时把按钮弄丢。
library;

import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/skin_part_pool.dart';
import 'package:mc_localizer_flutter/ui/manual_skin_painter_page.dart';

void main() {
  Future<void> pumpPage(WidgetTester tester) async {
    await tester.binding.setSurfaceSize(const Size(1100, 1000));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      const MaterialApp(home: ManualSkinPainterPage()),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('八种编辑方式齐备', (tester) async {
    await pumpPage(tester);

    // 画笔 / 橡皮 / 吸管 / 填充 / 直线 / 矩形 / 实心框 / 明暗
    const labels = ['画笔', '橡皮', '吸管', '填充', '直线', '矩形', '实心框', '明暗'];
    for (final l in labels) {
      expect(find.text(l), findsOneWidget, reason: '缺少工具「$l」');
    }
    // 每个工具都有自己的 key，便于脚本定位。
    for (final t in PaintTool.values) {
      expect(find.byKey(Key('manual_tool_${t.name}')), findsOneWidget);
    }
  });

  testWidgets('笔刷尺寸扩到 4 档', (tester) async {
    await pumpPage(tester);
    for (final s in [1, 2, 3, 4]) {
      expect(find.byKey(Key('manual_size_$s')), findsOneWidget);
    }
  });

  testWidgets('镜像开关可切换', (tester) async {
    await pumpPage(tester);
    final chip = find.byKey(const Key('manual_mirror'));
    expect(chip, findsOneWidget);

    final before = tester.widget<FilterChip>(chip).selected;
    await tester.tap(chip);
    await tester.pumpAndSettle();
    final after = tester.widget<FilterChip>(chip).selected;

    expect(after, isNot(before), reason: '点一下应该切换选中态');
  });

  testWidgets('撤销/重做按钮初始都禁用（没有可回退的操作）', (tester) async {
    await pumpPage(tester);
    final undo = tester.widget<IconButton>(
      find.byKey(const Key('manual_undo_appbar')),
    );
    final redo = tester.widget<IconButton>(
      find.byKey(const Key('manual_redo_appbar')),
    );
    expect(undo.onPressed, isNull);
    expect(redo.onPressed, isNull);
  });

  testWidgets('切到明暗工具后出现方向选择', (tester) async {
    await pumpPage(tester);

    // 其它工具下不该显示方向选择。
    expect(find.byKey(const Key('manual_shade_darken')), findsNothing);

    await tester.tap(find.byKey(const Key('manual_tool_shade')));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('manual_shade_darken')), findsOneWidget);
    expect(find.byKey(const Key('manual_shade_lighten')), findsOneWidget);
  });

  testWidgets('吸管/填充下隐藏笔刷尺寸（对它们无意义）', (tester) async {
    await pumpPage(tester);
    expect(find.byKey(const Key('manual_size_1')), findsOneWidget);

    await tester.tap(find.byKey(const Key('manual_tool_fill')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('manual_size_1')), findsNothing);
  });

  testWidgets('部位定位仍在，可进入与退出聚焦', (tester) async {
    await pumpPage(tester);

    expect(find.text('部位定位'), findsOneWidget);
    expect(find.byKey(const Key('manual_focus_clear')), findsNothing);

    await tester.tap(find.byKey(const Key('manual_region_头·面')));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('manual_focus_clear')), findsOneWidget,
        reason: '聚焦后要能回到全图');
  });

  testWidgets('外层部位按钮带「第二层壳」提示', (tester) async {
    await pumpPage(tester);

    final hatTip = find.ancestor(
      of: find.byKey(const Key('manual_region_外层·帽子')),
      matching: find.byType(Tooltip),
    );
    expect(hatTip, findsOneWidget);
    expect(tester.widget<Tooltip>(hatTip).message, contains('第二层壳'));
  });

  testWidgets('部件联想侧栏：23 类切换（含左侧四肢）、镜像、贴入入口常驻', (tester) async {
    await pumpPage(tester);
    // 类别 chip 是横向懒加载列表：加宽视口让全部 23 类都进视口，避免视口外不渲染。
    await tester.binding.setSurfaceSize(const Size(3600, 1000));
    await tester.pumpAndSettle();

    expect(find.textContaining('部件联想 · 真实皮肤提取'), findsOneWidget);
    for (final wire in [
      'brow', 'eye', 'mouth', 'collar', 'chest', 'hem', 'sleeve', 'glove',
      'belt', 'shoe', 'leftSleeve', 'leftGlove', 'leftBelt', 'leftShoe',
      'hatTop', 'hatFront', 'hatSide', 'hatBack', 'jacket', 'outerSleeve',
      'pants', 'leftOuterSleeve', 'leftPants',
    ]) {
      expect(find.byKey(Key('manual_part_cat_$wire')), findsOneWidget,
          reason: '缺少类别 chip: $wire');
    }
    expect(find.byKey(const Key('manual_part_mirror')), findsOneWidget);
    expect(find.byKey(const Key('manual_part_apply')), findsOneWidget);
    // 未选中部件时贴入按钮禁用，提示先点一个。
    expect(find.text('先点一个部件'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('部件候选可点选并贴入（注入真实池）', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1100, 1100));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final pool = SkinPartPool.fromJsonString(
      File('assets/skin_part_pool.json').readAsStringSync(),
    );
    await tester.pumpWidget(MaterialApp(
      home: ManualSkinPainterPage(partPoolOverride: pool),
    ));
    await tester.pumpAndSettle();

    // 候选网格出现（默认眼睛类，24 份），点第一个后按钮从"先点一个"变为贴入。
    expect(find.byKey(const Key('manual_part_shelf')), findsOneWidget);
    await tester.tap(find.byKey(const Key('manual_part_slot_0')));
    await tester.pumpAndSettle();
    expect(find.textContaining('贴入「眼睛」'), findsOneWidget);

    // 切换类别后选中清空，按钮回到未选状态。
    await tester.tap(find.byKey(const Key('manual_part_cat_collar')));
    await tester.pumpAndSettle();
    expect(find.text('先点一个部件'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('模式切换：贴片/整面替换/联动壳三态齐备', (tester) async {
    await pumpPage(tester);

    for (final mode in ['patch', 'panel', 'shell']) {
      expect(find.byKey(Key('manual_part_mode_$mode')), findsOneWidget);
    }
    // 默认贴片模式：17 类贴片 chip 在，整面类别 chip 不在。
    expect(find.byKey(const Key('manual_part_cat_eye')), findsOneWidget);
    expect(find.byKey(const Key('manual_part_cat_headFace')), findsNothing);

    // 切到整面：出现整面类别，贴片类别消失。
    await tester.tap(find.byKey(const Key('manual_part_mode_panel')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('manual_part_cat_headFace')), findsOneWidget);
    expect(find.byKey(const Key('manual_part_cat_bodyFront')), findsOneWidget);
    expect(find.byKey(const Key('manual_part_cat_eye')), findsNothing);

    // 切到联动壳：出现四套壳名，按钮初始禁用。
    await tester.tap(find.byKey(const Key('manual_part_mode_shell')));
    await tester.pumpAndSettle();
    for (final name in ['hat', 'jacket', 'outerSleeve', 'pants']) {
      expect(find.byKey(Key('manual_part_cat_$name')), findsOneWidget);
    }
    expect(find.text('先选一套联动壳'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('联动壳：选一套后可贴入整套六面（注入真实池）', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1100, 1200));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final pool = SkinPartPool.fromJsonString(
      File('assets/skin_part_pool.json').readAsStringSync(),
    );
    await tester.pumpWidget(MaterialApp(
      home: ManualSkinPainterPage(partPoolOverride: pool),
    ));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('manual_part_mode_shell')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('manual_part_shelf')), findsOneWidget);
    await tester.tap(find.byKey(const Key('manual_part_slot_0')));
    await tester.pumpAndSettle();
    expect(find.textContaining('整套六面'), findsOneWidget);

    // 切换壳套名后选中清空，按钮回到未选。
    await tester.tap(find.byKey(const Key('manual_part_cat_pants')));
    await tester.pumpAndSettle();
    expect(find.text('先选一套联动壳'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('货架最前面「无」：取消选择、不贴部件', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1100, 1200));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final pool = SkinPartPool.fromJsonString(
      File('assets/skin_part_pool.json').readAsStringSync(),
    );
    await tester.pumpWidget(MaterialApp(
      home: ManualSkinPainterPage(partPoolOverride: pool),
    ));
    await tester.pumpAndSettle();

    final none = find.byKey(const Key('manual_part_slot_none'));
    expect(none, findsOneWidget);
    // 初始无选中：按钮禁用且"无"高亮（通过文案判断）。
    expect(find.text('先点一个部件'), findsOneWidget);

    // 点第一个部件后按钮进入可贴入态。
    await tester.tap(find.byKey(const Key('manual_part_slot_0')));
    await tester.pumpAndSettle();
    expect(find.textContaining('并换成当前色'), findsOneWidget);

    // 再点"无"取消：回到未选状态。
    await tester.tap(none);
    await tester.pumpAndSettle();
    expect(find.text('先点一个部件'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('货架「无」在联动壳模式同样可取消选择', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1100, 1200));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final pool = SkinPartPool.fromJsonString(
      File('assets/skin_part_pool.json').readAsStringSync(),
    );
    await tester.pumpWidget(MaterialApp(
      home: ManualSkinPainterPage(partPoolOverride: pool),
    ));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('manual_part_mode_shell')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('manual_part_slot_0')));
    await tester.pumpAndSettle();
    expect(find.textContaining('整套六面'), findsOneWidget);

    await tester.tap(find.byKey(const Key('manual_part_slot_none')));
    await tester.pumpAndSettle();
    expect(find.text('先选一套联动壳'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('部件货架：2-3 列网格、40+无 41 格、纵向滚动可拖动', (tester) async {
    await tester.binding.setSurfaceSize(const Size(760, 1200));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final pool = SkinPartPool.fromJsonString(
      File('assets/skin_part_pool.json').readAsStringSync(),
    );
    await tester.pumpWidget(MaterialApp(
      home: ManualSkinPainterPage(partPoolOverride: pool),
    ));
    await tester.pumpAndSettle();

    final shelf = find.byKey(const Key('manual_part_shelf'));
    expect(shelf, findsOneWidget);

    // 每类 40 款 + 第 0 格"无" = 41 格。
    expect(find.byKey(const Key('manual_part_slot_none')), findsOneWidget);
    expect(find.byKey(const Key('manual_part_slot_39')), findsOneWidget);
    expect(find.byKey(const Key('manual_part_slot_40')), findsNothing);

    // Wrap 网格：760 宽应排 3 列（格子 68+间距 6）。
    final wrap = tester.widget<Wrap>(
      find.descendant(of: shelf, matching: find.byType(Wrap)),
    );
    expect(wrap.spacing, 6.0);
    expect(wrap.runSpacing, 6.0);

    // 有可拖动的滚动条，且纵向 SingleChildScrollView 初始 offset 为 0。
    expect(
      find.ancestor(of: shelf, matching: find.byType(Scrollbar)),
      findsWidgets,
    );
    final controller = tester.widget<SingleChildScrollView>(shelf).controller;
    expect(controller, isNotNull);
    expect(controller!.offset, 0.0);

    // 纵向网格天然响应滚轮，直接滚 controller 验证可滚动范围。
    controller.jumpTo(240);
    await tester.pumpAndSettle();
    expect(controller.offset, greaterThan(0.0));
    controller.jumpTo(0);
    await tester.pumpAndSettle();
    expect(controller.offset, 0.0);
    expect(tester.takeException(), isNull);
  });

  testWidgets('部件缩略图有实际绘制尺寸（不是 0 宽的空白）', (tester) async {
    await tester.binding.setSurfaceSize(const Size(760, 1200));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final pool = SkinPartPool.fromJsonString(
      File('assets/skin_part_pool.json').readAsStringSync(),
    );
    await tester.pumpWidget(MaterialApp(
      home: ManualSkinPainterPage(partPoolOverride: pool),
    ));
    await tester.pumpAndSettle();

    // 无 child 的 CustomPaint 会取 constraints.constrain(Size.zero)，
    // Expanded 的宽松宽度约束下会塌成 0 宽，缩略图整块空白。
    final thumb = find.descendant(
      of: find.byKey(const Key('manual_part_slot_0')),
      matching: find.byType(CustomPaint),
    );
    expect(thumb, findsWidgets);
    final size = tester.getSize(thumb.first);
    expect(size.width, greaterThan(20), reason: '缩略图画布宽度不能是 0');
    expect(size.height, greaterThan(20), reason: '缩略图画布高度不能是 0');
    expect(tester.takeException(), isNull);
  });

  testWidgets('「无」整格可点：点格子空白角也能取消选择', (tester) async {
    await tester.binding.setSurfaceSize(const Size(760, 1200));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final pool = SkinPartPool.fromJsonString(
      File('assets/skin_part_pool.json').readAsStringSync(),
    );
    await tester.pumpWidget(MaterialApp(
      home: ManualSkinPainterPage(partPoolOverride: pool),
    ));
    await tester.pumpAndSettle();

    // 先选一个部件，此时按钮文案不再是"先点一个部件"。
    await tester.tap(find.byKey(const Key('manual_part_slot_0')));
    await tester.pumpAndSettle();
    expect(find.text('先点一个部件'), findsNothing);

    // 点「无」格子的右下角：避开图标和文字，只有 opaque 命中才生效。
    final rect = tester.getRect(find.byKey(const Key('manual_part_slot_none')));
    await tester.tapAt(Offset(rect.right - 3, rect.bottom - 3));
    await tester.pumpAndSettle();
    expect(find.text('先点一个部件'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('滚轮在缩略图上只滚网格，不带着外层页面一起滚', (tester) async {
    await tester.binding.setSurfaceSize(const Size(760, 520));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final pool = SkinPartPool.fromJsonString(
      File('assets/skin_part_pool.json').readAsStringSync(),
    );
    await tester.pumpWidget(MaterialApp(
      home: ManualSkinPainterPage(partPoolOverride: pool),
    ));
    await tester.pumpAndSettle();

    final shelf = find.byKey(const Key('manual_part_shelf'));
    final grid = tester.widget<SingleChildScrollView>(shelf).controller!;
    final outer = find
        .ancestor(of: shelf, matching: find.byType(SingleChildScrollView))
        .last;
    final outerState = tester.state<ScrollableState>(
      find.descendant(of: outer, matching: find.byType(Scrollable)).first,
    );

    await tester.ensureVisible(shelf);
    await tester.pumpAndSettle();
    final outerBefore = outerState.position.pixels;

    // 鼠标停在网格上滚轮：网格滚，外层页面不动。
    final pointer = TestPointer(1, PointerDeviceKind.mouse);
    await tester.sendEventToBinding(pointer.hover(tester.getCenter(shelf)));
    await tester.sendEventToBinding(pointer.scroll(const Offset(0, 120)));
    await tester.pumpAndSettle();
    expect(grid.offset, greaterThan(0), reason: '网格应纵向滚动');
    expect(outerState.position.pixels, outerBefore,
        reason: '外层页面不应跟着滚');

    // 鼠标不在网格上滚轮：网格不滚（外层该滚就滚）。
    final gridBefore = grid.offset;
    final away = TestPointer(2, PointerDeviceKind.mouse);
    await tester.sendEventToBinding(away.hover(const Offset(10, 10)));
    await tester.sendEventToBinding(away.scroll(const Offset(0, 120)));
    await tester.pumpAndSettle();
    expect(grid.offset, gridBefore, reason: '不在网格上时网格不应滚');
    expect(tester.takeException(), isNull);
  });
}
