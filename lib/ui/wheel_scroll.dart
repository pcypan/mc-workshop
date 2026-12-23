import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';

/// 滚轮接管 + 边界滚动链的滚动容器。
///
/// 为什么需要它：项目里大量「外层页面滚动 + 内层固定高度列表」的组合。
/// Flutter 默认两层 Scrollable 会同时注册同一个滚轮事件，内层滚到边界后
/// 也不会把事件让出去——表现为「鼠标在列表上滚，整页跟着动」或者
/// 「滚到底就卡住，页面再也滚不动」。
///
/// 这里把规则写死成四条：
/// 1. 内层固定 [NeverScrollableScrollPhysics]，滚动完全由本组件接管，
///    内层和外层不会同时响应同一个滚轮事件；
/// 2. 用 `pointerSignalResolver` 抢占事件（全局同一事件只有一个回调生效），
///    所以滚这里就只滚这里，不会带着外层一起滚；
/// 3. 内层滚到边界后，剩余的滚动量交给最近的祖先 [Scrollable]（滚动链），
///    不会出现「滚到底卡住」；
/// 4. 鼠标不在本区域内时 [Listener] 不参与命中测试，事件自然归外层。
class WheelScrollView extends StatefulWidget {
  const WheelScrollView({
    super.key,
    required this.axis,
    required this.child,
    this.extent,
    this.controller,
    this.scrollKey,
    this.thumbVisibility = true,
  });

  /// 滚动方向。横向时滚轮的垂直量会被转成横向位移。
  final Axis axis;

  final Widget child;

  /// 沿滚动轴的视口长度（一般传固定高度）。为 null 时由父约束决定，
  /// 配合 `ConstrainedBox(maxHeight: …)` 就能实现「最多 N 高、内容少时收缩」。
  final double? extent;

  /// 外部自管滚动位置时传入（例如切换分类要归零）；不传则内部自建。
  final ScrollController? controller;

  /// 挂到内部 ScrollView 上的 key，供测试/定位使用。
  final Key? scrollKey;

  /// 滚动条是否常显；内容不溢出时不会画出来。
  final bool thumbVisibility;

  @override
  State<WheelScrollView> createState() => _WheelScrollViewState();
}

class _WheelScrollViewState extends State<WheelScrollView> {
  ScrollController? _ownCtrl;
  ScrollableState? _outer;

  ScrollController get _ctrl => widget.controller ?? (_ownCtrl ??= ScrollController());

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // 本组件内部没有 Scrollable，向上找到的就是外层的可滚祖先。
    _outer = Scrollable.maybeOf(context);
  }

  @override
  void dispose() {
    _ownCtrl?.dispose();
    super.dispose();
  }

  void _onPointerSignal(PointerSignalEvent event) {
    if (event is! PointerScrollEvent) return;
    if (!_ctrl.hasClients) return;
    final horizontal = widget.axis == Axis.horizontal;
    // 触摸板横向滑动优先用 dx，普通滚轮只用 dy。
    final delta = horizontal
        ? (event.scrollDelta.dx != 0
            ? event.scrollDelta.dx
            : event.scrollDelta.dy)
        : event.scrollDelta.dy;
    if (delta == 0) return;
    GestureBinding.instance.pointerSignalResolver.register(
      event,
      (PointerSignalEvent e) => _applyDelta(delta),
    );
  }

  void _applyDelta(double delta) {
    if (!_ctrl.hasClients) return;
    final p = _ctrl.position;
    var remaining = delta;
    if (p.maxScrollExtent > p.minScrollExtent) {
      final target =
          (p.pixels + delta).clamp(p.minScrollExtent, p.maxScrollExtent);
      final moved = target - p.pixels;
      if (moved != 0) p.jumpTo(target);
      remaining = delta - moved;
    }
    if (remaining == 0) return;
    // 到边界了：剩余量交给外层，避免滚轮卡在列表上。
    final outer = _outer;
    if (outer == null || !outer.position.hasContentDimensions) return;
    final op = outer.position;
    if (op.maxScrollExtent <= op.minScrollExtent) return;
    final target =
        (op.pixels + remaining).clamp(op.minScrollExtent, op.maxScrollExtent);
    if (target != op.pixels) op.jumpTo(target);
  }

  @override
  Widget build(BuildContext context) {
    final body = Scrollbar(
      controller: _ctrl,
      thumbVisibility: widget.thumbVisibility,
      child: Listener(
        onPointerSignal: _onPointerSignal,
        child: SingleChildScrollView(
          key: widget.scrollKey,
          controller: _ctrl,
          scrollDirection: widget.axis,
          physics: const NeverScrollableScrollPhysics(),
          child: widget.child,
        ),
      ),
    );
    final extent = widget.extent;
    return extent == null ? body : SizedBox(height: extent, child: body);
  }
}
