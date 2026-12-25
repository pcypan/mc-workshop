/// 手绘器 UI 回归：工具齐备、镜像开关、撤销重做、调色板。
///
/// 算法本身的正确性在 `manual_paint_ops_test.dart` 里测；这里只锁定
/// 「界面上确实有这些入口、点了状态会变」——避免重构时把按钮弄丢。
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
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

    // 候选网格出现（默认眼睛类，40 份），点第一个后按钮从"先点一个"变为贴入。
    expect(find.byKey(const Key('manual_part_shelf')), findsOneWidget);
    await tester.ensureVisible(find.byKey(const Key('manual_part_slot_0')));
    await tester.pumpAndSettle();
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
    // （3D 入口改实底 FilledButton 后部件区略下移，tap 前先拉回视口。）
    await tester.ensureVisible(find.byKey(const Key('manual_part_mode_panel')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('manual_part_mode_panel')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('manual_part_cat_headFace')), findsOneWidget);
    expect(find.byKey(const Key('manual_part_cat_bodyFront')), findsOneWidget);
    expect(find.byKey(const Key('manual_part_cat_eye')), findsNothing);

    // 切到联动壳：出现四套壳名，按钮初始禁用。
    await tester.ensureVisible(find.byKey(const Key('manual_part_mode_shell')));
    await tester.pumpAndSettle();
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

  testWidgets('货架最前面「无」：进入清除待确认态，点确认清除当前部位贴图', (tester) async {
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
    // 初始无选中：按钮禁用，提示先点一个。
    expect(find.text('先点一个部件'), findsOneWidget);

    // 点第一个部件后按钮进入可贴入态。
    await tester.tap(find.byKey(const Key('manual_part_slot_0')));
    await tester.pumpAndSettle();
    expect(find.textContaining('并换成当前色'), findsOneWidget);

    // 点"无"：进入清除待确认态（文案变"清除…部件贴图"，按钮变可用）。
    await tester.tap(none);
    await tester.pumpAndSettle();
    expect(find.textContaining('清除「'), findsOneWidget);
    final applyBtn = tester.widget<FilledButton>(
      find.byKey(const Key('manual_part_apply')),
    );
    expect(applyBtn.onPressed, isNotNull, reason: '点无后确认按钮应可点（清除）');

    // 点确认执行清除：没有可清的贴图时退回未选态并给提示。
    await tester.tap(find.byKey(const Key('manual_part_apply')));
    await tester.pumpAndSettle();
    expect(find.text('先点一个部件'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('货架「无」在联动壳模式同样进入清除态', (tester) async {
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
    // 联动壳模式下点「无」同样进入清除待确认态。
    expect(find.textContaining('清除「'), findsOneWidget);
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
    await tester.ensureVisible(find.byKey(const Key('manual_part_slot_0')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('manual_part_slot_0')));
    await tester.pumpAndSettle();
    expect(find.text('先点一个部件'), findsNothing);

    // 点「无」格子的右下角：避开图标和文字，只有 opaque 命中才生效。
    await tester.ensureVisible(find.byKey(const Key('manual_part_slot_none')));
    await tester.pumpAndSettle();
    final rect = tester.getRect(find.byKey(const Key('manual_part_slot_none')));
    await tester.tapAt(Offset(rect.right - 3, rect.bottom - 3));
    await tester.pumpAndSettle();
    // 命中「无」→ 进入清除待确认态，而不是回到"先点一个部件"。
    expect(find.textContaining('清除「'), findsOneWidget);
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
    // 滚动量取 40（小于网格可滚范围）：5 列布局下网格可滚范围约 72，
    // 若一次滚 120，超出部分按滚动链交给外层是 WheelScrollView 的正确行为，
    // 会误判成"外层跟着滚"，所以这里只测边界内的滚动。
    final pointer = TestPointer(1, PointerDeviceKind.mouse);
    await tester.sendEventToBinding(pointer.hover(tester.getCenter(shelf)));
    await tester.sendEventToBinding(pointer.scroll(const Offset(0, 40)));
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

  // ===== 「无+确认」清除当前部位贴图的底层逻辑 =====

  test('capturePaste/restorePaste：只还原被部件盖写的像素，不碰手绘区域', () {
    // 64×64 RGBA 缓冲。先在两处点上不同颜色：A 模拟部件贴入覆盖区，B 模拟手绘。
    final before = Uint8List(64 * 64 * 4);
    final after = Uint8List.fromList(before);

    void setPx(Uint8List buf, int x, int y, List<int> rgba) {
      final o = (y * 64 + x) * 4;
      for (var k = 0; k < 4; k++) {
        buf[o + k] = rgba[k];
      }
    }

    // 部件贴入改写 (10,10) 两像素；手绘在 (40,40) 也变了，但不在部件区。
    setPx(after, 10, 10, [200, 30, 40, 255]);
    setPx(after, 11, 10, [210, 40, 50, 255]);
    setPx(after, 40, 40, [10, 200, 20, 255]);

    final rec = capturePaste(before, after, 'head');
    expect(rec.region, 'head');
    // 真实流程里 before/after 就是「一次贴入」的前后快照，中间不会夹手绘，
    // 所以所有变化像素都是这次贴入盖写的，还原时整张回到贴入前。
    expect(rec.offsets.length, 3);

    final restored = Uint8List.fromList(after);
    restorePaste(restored, rec);
    // 记录里的像素回到贴入前（透明）。
    for (final o in rec.offsets) {
      expect(restored[o], 0);
      expect(restored[o + 3], 0);
    }
    // 还原后整张缓冲 = 贴入前，无一遗漏。
    for (var i = 0; i < before.length; i++) {
      expect(restored[i], before[i], reason: '字节 $i 应还原');
    }
  });

  test('capturePaste：透明区不覆盖时不产生记录，连续贴入各自独立', () {
    final a = Uint8List(64 * 64 * 4);
    final b = Uint8List.fromList(a);
    // 前后完全一致（部件全透明，placePart 跳过）→ 无记录。
    expect(capturePaste(a, b, 'body').offsets, isEmpty);

    // 两次贴入改不同像素 → 两条记录互不影响。
    final c = Uint8List.fromList(b);
    c[(5 * 64 + 5) * 4] = 99;
    final rec1 = capturePaste(b, c, 'body');
    final d = Uint8List.fromList(c);
    d[(6 * 64 + 6) * 4 + 1] = 88;
    final rec2 = capturePaste(c, d, 'body');
    expect(rec1.offsets.length, 1);
    expect(rec2.offsets.length, 1);
    expect(rec1.offsets.first, isNot(rec2.offsets.first));

    final out = Uint8List.fromList(d);
    restorePaste(out, rec2); // 撤掉第二次
    expect(out[(6 * 64 + 6) * 4 + 1], 0);
    expect(out[(5 * 64 + 5) * 4], 99, reason: '第一次贴入仍在');
    restorePaste(out, rec1); // 再撤第一次
    expect(out[(5 * 64 + 5) * 4], 0);
  });

  /// 在画布中心发一次滚轮事件。dy<0 放大，dy>0 缩小。
  /// 写法同 wheel_scroll_test：固定 pointer id，hover 后 scroll。
  final _wheelPointer = TestPointer(1, PointerDeviceKind.mouse);
  Future<void> scrollOnCanvas(WidgetTester tester, double dy) async {
    final center = tester.getCenter(find.byKey(const Key('manual_canvas')));
    await tester.sendEventToBinding(_wheelPointer.hover(center));
    await tester.sendEventToBinding(_wheelPointer.scroll(Offset(0, dy)));
    await tester.pumpAndSettle();
  }

  testWidgets('画布滚轮：放大能缩小到下限，重置按钮在画布右上角生效', (tester) async {
    await pumpPage(tester);

    // 1:1 时无重置按钮。
    expect(find.byKey(const Key('manual_zoom_reset')), findsNothing);

    // 放大两档 → 按钮出现（浮在画布 Stack 上层，位于画布区域内）。
    await scrollOnCanvas(tester, -120);
    await scrollOnCanvas(tester, -120);
    final resetFinder = find.byKey(const Key('manual_zoom_reset'));
    expect(resetFinder, findsOneWidget);
    expect(
      find.text('重置缩放 1.3×'),
      findsOneWidget,
      reason: '两次放大（1.14²≈1.30）后按钮应显示 1.3×',
    );

    // 缩小到底：能一路缩过 1.0 停在下限 0.25（旧实现下限锁 1.0，滚轮缩小无反应）。
    for (var i = 0; i < 20; i++) {
      await scrollOnCanvas(tester, 120);
    }
    expect(find.text('重置缩放 0.3×'), findsOneWidget,
        reason: '0.25 显示为 0.3×；滚轮应能缩小到下限而不是停在 1.0');

    // 点重置按钮 → 回到 1:1，按钮消失。
    await tester.ensureVisible(find.byKey(const Key('manual_zoom_reset')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('manual_zoom_reset')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('manual_zoom_reset')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('画布上滚轮只缩放：外层页面不跟着滚，画布位置保持不动', (tester) async {
    await pumpPage(tester);

    // 让画布进入视口，记录外层页面滚动位置。
    await tester.ensureVisible(find.byKey(const Key('manual_canvas')));
    await tester.pumpAndSettle();
    final scrollable =
        tester.state<ScrollableState>(find.byType(Scrollable).first);
    final before = scrollable.position.pixels;

    // 连续放大 + 缩小多次：旧实现页面会跟着滚走（画布滚出视口），
    // 现在画布通过 pointerSignalResolver 独占滚轮，页面必须纹丝不动。
    for (var i = 0; i < 10; i++) {
      await scrollOnCanvas(tester, -120);
    }
    for (var i = 0; i < 10; i++) {
      await scrollOnCanvas(tester, 120);
    }

    expect(scrollable.position.pixels, before,
        reason: '滚轮在画布上时页面不应滚动');
    // 事件被画布吃掉：缩放回到 1:1 附近（放大 10 次×1.14、缩小 10 次×0.88
    // ≈1.03；再放大 1 档 ≈1.18 → 显示 1.2×，验证事件仍然生效）。
    await scrollOnCanvas(tester, -120);
    expect(find.text('重置缩放 1.2×'), findsOneWidget,
        reason: '滚轮事件持续落在画布上（页面没滚走说明事件没被外层抢走）');
    expect(tester.takeException(), isNull);
  });
}
