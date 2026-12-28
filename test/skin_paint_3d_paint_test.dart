/// 三期 3D 涂画回归：
///   - SkinPaintEvent 解析（页面 postMessage → Dart 事件）；
///   - 手绘页 3D 面板开关与降级（WebView 不可用时只提示、不改状态）；
///   - down/move/up 走与 2D 同一套笔触函数：像素落笔、整笔可撤销、
///     未开启/退出涂画时喂事件不落笔。
library;

import 'dart:typed_data';

import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/ui/manual_skin_painter_page.dart';
import 'package:mc_localizer_flutter/ui/skin_edit_layers.dart';
import 'package:mc_localizer_flutter/ui/skin_paint_3d_view.dart';

/// 从画布 CustomPaint 里取当前的 64×64 RGBA 像素缓冲（_SkinCanvasPainter.pixels）。
Uint8List? _pixelBuf(WidgetTester tester) {
  for (final w in tester.widgetList<CustomPaint>(find.byType(CustomPaint))) {
    final p = w.painter;
    if (p == null) continue;
    try {
      final px = (p as dynamic).pixels;
      if (px is Uint8List) return px;
    } catch (_) {
      // 不是画布 painter
    }
  }
  return null;
}

int _paintedCount(Uint8List px) {
  var n = 0;
  for (var i = 3; i < px.length; i += 4) {
    if (px[i] != 0) n++;
  }
  return n;
}

SkinPaintEvent _ev(SkinPaintPhase phase, [int gx = 0, int gy = 0]) =>
    SkinPaintEvent(
      phase,
      phase == SkinPaintPhase.up
          ? null
          : SkinTexelHit(gx: gx, gy: gy, part: 'body', outer: false),
    );

void main() {
  group('SkinPaintEvent.tryParse（页面 postMessage → Dart）', () {
    test('down / move 带命中格，up 不带', () {
      final down = SkinPaintEvent.tryParse({
        'type': 'paint',
        'phase': 'down',
        'hit': true,
        'gx': 20,
        'gy': 31,
        'part': 'body',
        'layer': 'outer',
      })!;
      expect(down.phase, SkinPaintPhase.down);
      expect(down.hit!.gx, 20);
      expect(down.hit!.gy, 31);
      expect(down.hit!.part, 'body');
      expect(down.hit!.outer, isTrue);

      final move = SkinPaintEvent.tryParse(
        '{"type":"paint","phase":"move","hit":true,"gx":21,"gy":31,"part":"head","layer":"inner"}',
      )!;
      expect(move.phase, SkinPaintPhase.move);
      expect(move.hit!.gx, 21);
      expect(move.hit!.outer, isFalse);

      final up = SkinPaintEvent.tryParse({'type': 'paint', 'phase': 'up', 'hit': false})!;
      expect(up.phase, SkinPaintPhase.up);
      expect(up.hit, isNull);
    });

    test('down/move 未命中时 hit 为空；非涂画消息与乱码返回 null', () {
      final miss = SkinPaintEvent.tryParse(
          {'type': 'paint', 'phase': 'down', 'hit': false})!;
      expect(miss.phase, SkinPaintPhase.down);
      expect(miss.hit, isNull);

      expect(SkinPaintEvent.tryParse({'type': 'other', 'phase': 'down'}), isNull);
      expect(SkinPaintEvent.tryParse({'type': 'paint', 'phase': 'tap'}), isNull);
      expect(SkinPaintEvent.tryParse('not json'), isNull);
      expect(SkinPaintEvent.tryParse(null), isNull);
      expect(SkinPaintEvent.tryParse([1, 2, 3]), isNull);
    });

    test('坐标越界会被夹回 0..63', () {
      final ev = SkinPaintEvent.tryParse(
          {'type': 'paint', 'phase': 'move', 'hit': true, 'gx': 99, 'gy': -3})!;
      expect(ev.hit!.gx, 63);
      expect(ev.hit!.gy, 0);
    });
  });

  group('手绘页 3D 涂画接线', () {
    Future<void> openPanel(WidgetTester tester, {required bool allow}) async {
      await tester.binding.setSurfaceSize(const Size(1200, 1200));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(MaterialApp(
        home: ManualSkinPainterPage(debugAllow3dPaint: allow),
      ));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.byKey(const Key('manual_3d_toggle')));
      await tester.tap(find.byKey(const Key('manual_3d_toggle')));
      await tester.pumpAndSettle();
    }

    testWidgets('WebView 不可用（生产默认）：点开关只提示，不进入涂画', (tester) async {
      await openPanel(tester, allow: false);
      expect(find.byKey(const Key('manual_3d_panel')), findsOneWidget);
      final chip = find.byKey(const Key('manual_3d_paint'));
      expect(chip, findsOneWidget);
      await tester.ensureVisible(chip);
      await tester.tap(chip);
      await tester.pumpAndSettle();
      expect(tester.widget<FilterChip>(chip).selected, isFalse);
      expect(find.textContaining('3D 涂画不可用'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('未开启涂画时喂事件不落笔', (tester) async {
      await openPanel(tester, allow: true);
      final dynamic st = tester.state(find.byType(ManualSkinPainterPage));
      st.debugFeed3dPaint(_ev(SkinPaintPhase.down, 20, 20));
      st.debugFeed3dPaint(_ev(SkinPaintPhase.move, 21, 20));
      st.debugFeed3dPaint(_ev(SkinPaintPhase.up));
      await tester.pump();
      final px = _pixelBuf(tester);
      expect(px, isNotNull);
      expect(_paintedCount(px!), 0);
      expect(
        tester.widget<IconButton>(find.byKey(const Key('manual_undo_appbar'))).onPressed,
        isNull,
      );
    });

    testWidgets('开启后 down/move/up 落笔：逐格写入、整笔可撤销、提示已写入', (tester) async {
      await openPanel(tester, allow: true);
      final chip = find.byKey(const Key('manual_3d_paint'));
      await tester.ensureVisible(chip);
      await tester.tap(chip);
      await tester.pumpAndSettle();
      expect(tester.widget<FilterChip>(chip).selected, isTrue);

      final dynamic st = tester.state(find.byType(ManualSkinPainterPage));
      st.debugFeed3dPaint(_ev(SkinPaintPhase.down, 20, 20));
      st.debugFeed3dPaint(_ev(SkinPaintPhase.move, 21, 20));
      st.debugFeed3dPaint(_ev(SkinPaintPhase.move, 22, 20));
      st.debugFeed3dPaint(_ev(SkinPaintPhase.up));
      await tester.pump(const Duration(milliseconds: 200));
      await tester.pumpAndSettle();

      int alphaAt(Uint8List px, int x, int y) => px[(y * 64 + x) * 4 + 3];
      final px = _pixelBuf(tester)!;
      expect(alphaAt(px, 20, 20), greaterThan(0));
      expect(alphaAt(px, 21, 20), greaterThan(0));
      expect(alphaAt(px, 22, 20), greaterThan(0));
      expect(alphaAt(px, 19, 20), 0);
      expect(alphaAt(px, 20, 21), 0);
      expect(find.textContaining('一笔已写入'), findsOneWidget);
      expect(
        tester.widget<IconButton>(find.byKey(const Key('manual_undo_appbar'))).onPressed,
        isNotNull,
      );

      // 撤销：整笔回滚到透明
      await tester.tap(find.byKey(const Key('manual_undo_appbar')));
      await tester.pump(const Duration(milliseconds: 200));
      await tester.pumpAndSettle();
      final px2 = _pixelBuf(tester)!;
      expect(alphaAt(px2, 20, 20), 0);
      expect(alphaAt(px2, 21, 20), 0);
      expect(alphaAt(px2, 22, 20), 0);
      expect(
        tester.widget<IconButton>(find.byKey(const Key('manual_redo_appbar'))).onPressed,
        isNotNull,
      );

      // 关闭涂画后不再接收落笔（不误画）
      await tester.ensureVisible(chip);
      await tester.tap(chip);
      await tester.pumpAndSettle();
      expect(tester.widget<FilterChip>(chip).selected, isFalse);
      st.debugFeed3dPaint(_ev(SkinPaintPhase.down, 30, 30));
      st.debugFeed3dPaint(_ev(SkinPaintPhase.move, 31, 30));
      st.debugFeed3dPaint(_ev(SkinPaintPhase.up));
      await tester.pump(const Duration(milliseconds: 200));
      final px3 = _pixelBuf(tester)!;
      expect(alphaAt(px3, 30, 30), 0);
      expect(alphaAt(px3, 31, 30), 0);

      // 等防抖草稿定时器走完，避免 pending timer
      await tester.pump(const Duration(milliseconds: 900));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });

    testWidgets('对比原图（只读）时 3D 落笔被拦下，不改像素', (tester) async {
      // 图像编解码走真实事件循环，需在 runAsync 里等待
      final blankPng = await tester.runAsync(() =>
          encodeLayerPng(Uint8List(64 * 64 * 4), SkinEditLayer.skin));
      final warns = <String>[];
      await tester.binding.setSurfaceSize(const Size(1200, 1200));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(MaterialApp(
        home: ManualSkinPainterPage(
          debugAllow3dPaint: true,
          initialPng: blankPng,
          onWarn: warns.add,
        ),
      ));
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 300)));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.byKey(const Key('manual_3d_toggle')));
      await tester.tap(find.byKey(const Key('manual_3d_toggle')));
      await tester.pumpAndSettle();
      final chip = find.byKey(const Key('manual_3d_paint'));
      await tester.ensureVisible(chip);
      await tester.tap(chip);
      await tester.pumpAndSettle();

      // 有原图后「对比」可用：点它切到只读原图模式
      final compare = find.byKey(const Key('manual_compare'));
      expect(tester.widget<IconButton>(compare).onPressed, isNotNull);
      // 直接触发按钮回调（避免应用栏拖动层拦截命中测试）
      tester.widget<IconButton>(compare).onPressed!.call();
      await tester.pumpAndSettle();
      // 图层面板常驻后，图层可见性也用 visibility 眼睛图标——
      // 这里限定在「对比」按钮内断言，避免与图层面板的眼睛撞车。
      expect(
        find.descendant(
          of: find.byKey(const Key('manual_compare')),
          matching: find.byIcon(Icons.visibility),
        ),
        findsOneWidget,
        reason: '应已切到只读原图模式',
      );
      expect(tester.widget<FilterChip>(chip).selected, isTrue,
          reason: '对比切换后 3D 涂画开关应保持开启');

      final dynamic st = tester.state(find.byType(ManualSkinPainterPage));
      st.debugFeed3dPaint(_ev(SkinPaintPhase.down, 40, 40));
      st.debugFeed3dPaint(_ev(SkinPaintPhase.move, 41, 40));
      st.debugFeed3dPaint(_ev(SkinPaintPhase.up));
      await tester.pump(const Duration(milliseconds: 200));
      await tester.pump(const Duration(milliseconds: 900));
      await tester.pumpAndSettle();
      expect(warns.any((w) => w.contains('对比模式')), isTrue,
          reason: '只读模式应有提示：$warns');
      // 原模式下显示的是原图缓冲（全透明），无论如何追加事件不应出现异常或脏像素
      final px = _pixelBuf(tester)!;
      expect(_paintedCount(px), 0);
      expect(tester.takeException(), isNull);
    });

    testWidgets('3D 视图上滚轮只缩放：外层页面不跟着滚', (tester) async {
      await openPanel(tester, allow: true);
      // 面板外层是可滚动页面：找到第一个 Scrollable 并记下初始位置。
      final scrollable = find.byType(Scrollable).first;
      await tester.ensureVisible(find.byKey(const Key('manual_3d_panel')));
      await tester.pumpAndSettle();
      final dynamic before = tester.state<ScrollableState>(scrollable).position.pixels;

      // 在 3D 视图区域连滚 10 次（TestPointer 固定 id，写法同 wheel_scroll_test）。
      final view3d = find.byType(SkinPaint3dView);
      expect(view3d, findsOneWidget);
      final pointer = TestPointer(7, PointerDeviceKind.mouse);
      for (var i = 0; i < 10; i++) {
        await tester.ensureVisible(find.byKey(const Key('manual_3d_panel')));
        await tester.pumpAndSettle();
        final center = tester.getCenter(view3d);
        await tester.sendEventToBinding(pointer.hover(center));
        await tester.sendEventToBinding(pointer.scroll(const Offset(0, 120)));
        await tester.pumpAndSettle();
      }

      final dynamic after = tester.state<ScrollableState>(scrollable).position.pixels;
      expect(after, before,
          reason: '滚轮应被 3D 视图独占（resolver 空注册抢在 Scrollable 前），页面不滚动');
      expect(tester.takeException(), isNull);
    });
  });
}