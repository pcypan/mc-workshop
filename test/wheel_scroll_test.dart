import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/ui/wheel_scroll.dart';

/// [WheelScrollView] 的三条硬规则：
/// 1. 鼠标在本区域内滚轮 → 只滚本区域，外层页面不动；
/// 2. 滚到边界后剩余量交给外层（滚动链），不会卡住；
/// 3. 鼠标不在本区域内 → 本区域不动，事件归外层。
///
/// 这三条曾经在皮肤手绘器、资源获取页、皮肤生成页同时踩过：两层 Scrollable
/// 抢同一个 PointerScrollEvent，表现为「滚列表整页跟着动」或「滚到底滚不动」。
void main() {
  /// 外层可滚页面 + 内层 WheelScrollView，内层内容沿滚动轴方向有 40 项。
  Widget host({required Axis axis}) {
    final horizontal = axis == Axis.horizontal;
    final items = [
      for (var i = 0; i < 40; i++)
        horizontal
            ? const SizedBox(width: 40, height: 60)
            : const SizedBox(width: 200, height: 40),
    ];
    return MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(
          key: const Key('outer'),
          child: Column(
            children: [
              const SizedBox(height: 20),
              WheelScrollView(
                axis: axis,
                // 横向/纵向都以「高度」作为视口长度。
                extent: horizontal ? 60 : 200,
                scrollKey: const Key('inner'),
                child: horizontal
                    ? Row(children: items)
                    : Column(children: items),
              ),
              // 撑高外层，让外层页面自己也真能滚。
              const SizedBox(height: 1600),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> wheelAt(WidgetTester tester, Offset pos, double dy) async {
    final pointer = TestPointer(1, PointerDeviceKind.mouse);
    await tester.sendEventToBinding(pointer.hover(pos));
    await tester.sendEventToBinding(pointer.scroll(Offset(0, dy)));
    await tester.pumpAndSettle();
  }

  for (final axis in [Axis.horizontal, Axis.vertical]) {
    testWidgets('${axis.name}：区域内滚轮只滚本区域，不带动外层', (tester) async {
      await tester.binding.setSurfaceSize(const Size(800, 600));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(host(axis: axis));
      await tester.pumpAndSettle();

      final inner = tester
          .widget<SingleChildScrollView>(find.byKey(const Key('inner')))
          .controller!;
      final outerState =
          tester.state<ScrollableState>(find.byType(Scrollable).first);

      await wheelAt(tester, tester.getCenter(find.byKey(const Key('inner'))), 120);
      expect(inner.offset, greaterThan(0), reason: '内层应滚动');
      expect(outerState.position.pixels, 0.0, reason: '外层不应跟着滚');
    });

    testWidgets('${axis.name}：滚到边界后剩余量交给外层（滚动链）', (tester) async {
      await tester.binding.setSurfaceSize(const Size(800, 600));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(host(axis: axis));
      await tester.pumpAndSettle();

      final inner = tester
          .widget<SingleChildScrollView>(find.byKey(const Key('inner')))
          .controller!;
      final outerState =
          tester.state<ScrollableState>(find.byType(Scrollable).first);
      expect(outerState.position.maxScrollExtent, greaterThan(0),
          reason: '外层页面必须可滚才能验证滚动链');

      final center = tester.getCenter(find.byKey(const Key('inner')));
      // 先滚到内层底部。
      await wheelAt(tester, center, 5000);
      expect(inner.offset, inner.position.maxScrollExtent);

      // 再滚：内层已到边界，剩余量应交给外层。
      await wheelAt(tester, center, 200);
      expect(outerState.position.pixels, greaterThan(0),
          reason: '内层到边界后应把滚轮让给外层');
    });
  }

  testWidgets('鼠标不在区域内时本区域不响应', (tester) async {
    await tester.binding.setSurfaceSize(const Size(800, 600));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(host(axis: Axis.horizontal));
    await tester.pumpAndSettle();

    final inner = tester
        .widget<SingleChildScrollView>(find.byKey(const Key('inner')))
        .controller!;

    // 点在下方的空白处（内层只占顶部 60 高）。
    await wheelAt(tester, const Offset(400, 500), 200);
    expect(inner.offset, 0.0, reason: '鼠标不在区域内，内层不应滚动');
  });
}
