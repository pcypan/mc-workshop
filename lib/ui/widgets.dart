// MC 风格通用组件：对应 UI 预览稿的卡片 / 按钮 / 表格 / 状态条 / 合成台。
// 纯展示组件，不含业务逻辑。
library;

import 'package:material_ui/material_ui.dart';

import 'theme.dart';

/// 忙碌态图标：busy 时显示旋转指示器，否则显示原图标。
/// 用于替代「点了只变灰、不知道在忙」的按钮反馈，尺寸与原图标一致不撑破布局。
class McBusyIcon extends StatelessWidget {
  const McBusyIcon({
    super.key,
    required this.busy,
    required this.icon,
    this.size = 18,
    this.color,
    this.strokeWidth = 2,
  });

  final bool busy;
  final IconData icon;
  final double size;
  final Color? color;
  final double strokeWidth;

  @override
  Widget build(BuildContext context) {
    if (!busy) return Icon(icon, size: size, color: color);
    return SizedBox(
      width: size,
      height: size,
      child: CircularProgressIndicator(
        strokeWidth: strokeWidth,
        valueColor: AlwaysStoppedAnimation<Color>(
          color ?? Theme.of(context).colorScheme.primary,
        ),
      ),
    );
  }
}

/// 页面头：标题 + 描述 + 右侧操作。
class McPageHead extends StatelessWidget {
  const McPageHead({
    super.key,
    required this.title,
    required this.desc,
    this.actions = const [],
  });

  final String title;
  final String desc;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    final c = McColors.of(context);
    return Container(
      padding: const EdgeInsets.fromLTRB(24, 18, 24, 15),
      decoration: BoxDecoration(
        color: c.card.withValues(alpha: 0.4),
        border: Border(bottom: BorderSide(color: c.line2)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // 标题左侧强调色竖条，与面板 / 导航的视觉语汇统一。
          Container(
            width: 4,
            height: 34,
            margin: const EdgeInsets.only(right: 13, top: 1),
            decoration: BoxDecoration(
              color: c.grass,
              borderRadius: BorderRadius.circular(3),
            ),
          ),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: TextStyle(
                    fontSize: 20,
                    fontWeight: FontWeight.w700,
                    color: c.text,
                    letterSpacing: 0.2,
                  ),
                ),
                const SizedBox(height: 5),
                Text(desc, style: TextStyle(fontSize: 12, color: c.muted)),
              ],
            ),
          ),
          if (actions.isNotEmpty) ...[
            const SizedBox(width: 16),
            Row(children: actions),
          ],
        ],
      ),
    );
  }
}

/// 带标题栏的面板（预览里的 .panel / .card-head）。
class McPanel extends StatelessWidget {
  const McPanel({
    super.key,
    required this.title,
    this.note,
    this.icon,
    required this.child,
    this.padding = const EdgeInsets.all(14),
    this.fill = false,
  });

  final String title;
  final String? note;
  final IconData? icon;
  final Widget child;
  final EdgeInsets padding;
  final bool fill;

  @override
  Widget build(BuildContext context) {
    final c = McColors.of(context);
    final body = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: fill ? MainAxisSize.max : MainAxisSize.min,
      children: [
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 12),
          decoration: BoxDecoration(
            color: c.card2.withValues(alpha: 0.5),
            border: Border(bottom: BorderSide(color: c.line2)),
          ),
          child: Row(
            children: [
              // 标题左侧强调色竖条：给每个面板一个视觉锚点（借鉴 PCL2）。
              Container(
                width: 3,
                height: 13,
                decoration: BoxDecoration(
                  color: c.grass,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
              const SizedBox(width: 9),
              if (icon != null) ...[
                Icon(icon, size: 15, color: c.grass),
                const SizedBox(width: 8),
              ],
              Text(
                title,
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                  color: c.text,
                ),
              ),
              if (note != null) ...[
                const Spacer(),
                Flexible(
                  child: Text(
                    note!,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 11.5, color: c.muted),
                  ),
                ),
              ],
            ],
          ),
        ),
        if (fill)
          Expanded(
            child: Padding(padding: padding, child: child),
          )
        else
          Padding(padding: padding, child: child),
      ],
    );
    return Container(
      decoration: BoxDecoration(
        color: c.card,
        border: Border.all(color: c.line),
        borderRadius: BorderRadius.circular(McShapeTheme.of(context)),
        boxShadow: mcCardShadow(Theme.of(context).brightness),
      ),
      clipBehavior: Clip.antiAlias,
      child: body,
    );
  }
}

/// 纯卡片容器。
class McCardBox extends StatelessWidget {
  const McCardBox({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(14),
    this.border = true,
  });

  final Widget child;
  final EdgeInsets padding;
  final bool border;

  @override
  Widget build(BuildContext context) {
    final c = McColors.of(context);
    return Container(
      padding: padding,
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: c.card,
        border: border ? Border.all(color: c.line) : null,
        borderRadius: BorderRadius.circular(McShapeTheme.of(context)),
        boxShadow: mcCardShadow(Theme.of(context).brightness),
      ),
      child: child,
    );
  }
}

/// 工具栏（预览里的 .toolbar）。
class McToolbar extends StatelessWidget {
  const McToolbar({
    super.key,
    required this.children,
    this.bottomBorder = true,
    this.verticalPadding = 12,
  });

  final List<Widget> children;
  final bool bottomBorder;
  final double verticalPadding;

  @override
  Widget build(BuildContext context) {
    final c = McColors.of(context);
    return Container(
      width: double.infinity,
      padding: EdgeInsets.symmetric(horizontal: 24, vertical: verticalPadding),
      decoration: BoxDecoration(
        border: bottomBorder
            ? Border(bottom: BorderSide(color: c.line2))
            : null,
      ),
      child: Wrap(
        spacing: 8,
        runSpacing: 8,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: children,
      ),
    );
  }
}

/// 筛选 chip（预览里的 .chip）。
class McChip extends StatelessWidget {
  const McChip({
    super.key,
    required this.label,
    required this.selected,
    required this.onTap,
    this.count,
    this.icon,
  });

  final String label;
  final bool selected;
  final VoidCallback? onTap;
  final int? count;

  /// 可选前置图标，传入后会显示在文字左侧并跟随选中态着色。
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    final c = McColors.of(context);
    final active = selected ? c.grass : c.muted;
    return InkWell(
      borderRadius: BorderRadius.circular(5),
      onTap: onTap,
      child: Container(
        height: 28,
        padding: const EdgeInsets.symmetric(horizontal: 11),
        decoration: BoxDecoration(
          color: selected ? c.grassSoft : Colors.transparent,
          border: Border.all(color: selected ? c.grassDeep : c.line),
          borderRadius: BorderRadius.circular(5),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (icon != null) ...[
              Icon(icon, size: 14, color: active),
              const SizedBox(width: 5),
            ],
            Text(label, style: TextStyle(fontSize: 11.5, color: active)),
            if (count != null) ...[
              const SizedBox(width: 6),
              Text('$count', style: TextStyle(fontSize: 10.5, color: active)),
            ],
          ],
        ),
      ),
    );
  }
}

enum McTone { neutral, ok, run, err, warn }

/// 状态标签（预览里的 .pill）。
class McPill extends StatelessWidget {
  const McPill(this.label, {super.key, this.tone = McTone.neutral});

  final String label;
  final McTone tone;

  @override
  Widget build(BuildContext context) {
    final c = McColors.of(context);
    final color = switch (tone) {
      McTone.ok => c.grass,
      McTone.run => c.diamond,
      McTone.err => c.red,
      McTone.warn => c.gold,
      McTone.neutral => c.muted,
    };
    return Container(
      height: 21,
      padding: const EdgeInsets.symmetric(horizontal: 8),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.1),
        border: Border.all(color: color.withValues(alpha: 0.38)),
        borderRadius: BorderRadius.circular(4),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 5,
            height: 5,
            decoration: BoxDecoration(
              color: color,
              borderRadius: BorderRadius.circular(1),
            ),
          ),
          const SizedBox(width: 5),
          Text(label, style: TextStyle(fontSize: 11, color: color)),
        ],
      ),
    );
  }
}

/// 状态条里的一小段文字；[bold] 用主文本色加粗。
class McT extends StatelessWidget {
  const McT(this.text, {super.key, this.bold = false, this.mono = false});

  final String text;
  final bool bold;
  final bool mono;

  @override
  Widget build(BuildContext context) {
    final c = McColors.of(context);
    return Text(
      text,
      style: (mono ? McColors.mono : const TextStyle()).copyWith(
        fontSize: 11.5,
        color: bold ? c.text2 : c.muted,
        fontWeight: bold ? FontWeight.w600 : FontWeight.normal,
      ),
    );
  }
}

/// 底部状态条（预览里的 .statusbar）。
class McStatusBar extends StatelessWidget {
  const McStatusBar({super.key, required this.items, this.trailing = const []});

  final List<Widget> items;
  final List<Widget> trailing;

  @override
  Widget build(BuildContext context) {
    final c = McColors.of(context);
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
      decoration: BoxDecoration(
        color: c.card2,
        border: Border.all(color: c.line),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Wrap(
        spacing: 10,
        runSpacing: 6,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [...items, ...trailing],
      ),
    );
  }
}

/// 键值行（预览里的 .kv-row）。
class McKvRow extends StatelessWidget {
  const McKvRow(
    this.k,
    this.v, {
    super.key,
    this.highlight = false,
    this.mono = false,
  });

  final String k;
  final String v;
  final bool highlight;
  final bool mono;

  @override
  Widget build(BuildContext context) {
    final c = McColors.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 64,
            child: Text(k, style: TextStyle(fontSize: 12, color: c.muted)),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              v,
              style: (mono ? McColors.mono : const TextStyle()).copyWith(
                fontSize: mono ? 11.5 : 12,
                color: highlight ? c.grass : c.text2,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// 元信息条（预览里的 .meta-strip）。
class McMetaStrip extends StatelessWidget {
  const McMetaStrip({super.key, required this.cells});

  final List<(String, String)> cells;

  @override
  Widget build(BuildContext context) {
    final c = McColors.of(context);
    return Container(
      decoration: BoxDecoration(
        color: c.card,
        border: Border.all(color: c.line),
        borderRadius: BorderRadius.circular(8),
      ),
      clipBehavior: Clip.antiAlias,
      child: Row(
        children: [
          for (var i = 0; i < cells.length; i++) ...[
            if (i > 0) Container(width: 1, height: 46, color: c.line2),
            Expanded(
              flex: i == 0 ? 2 : 1,
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 11,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      cells[i].$1,
                      style: TextStyle(fontSize: 10.5, color: c.muted),
                    ),
                    const SizedBox(height: 5),
                    Text(
                      cells[i].$2,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: McColors.mono.copyWith(
                        fontSize: 12,
                        color: c.text2,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// 像素分段进度条（预览里的 .segbar）。
class McSegBar extends StatelessWidget {
  const McSegBar({super.key, required this.progress, this.segments = 12});

  final double progress;
  final int segments;

  @override
  Widget build(BuildContext context) {
    final c = McColors.of(context);
    return Wrap(
      spacing: 3,
      runSpacing: 3,
      children: [
        for (var i = 0; i < segments; i++)
          Container(
            width: 16,
            height: 9,
            decoration: BoxDecoration(
              color: i < (progress * segments).floor()
                  ? c.grass
                  : (i == (progress * segments).floor() && progress > 0)
                  ? c.grassSoft
                  : c.card2,
              border: Border.all(
                color: i < (progress * segments).floor() ? c.grass : c.line,
              ),
              borderRadius: BorderRadius.circular(1),
            ),
          ),
      ],
    );
  }
}

enum McStepState { todo, now, done }

class McStepData {
  const McStepData(this.title, this.desc, this.state, {this.progress});
  final String title;
  final String desc;
  final McStepState state;
  final double? progress;
}

/// 编号步骤列表（预览里的 .steps）。
class McSteps extends StatelessWidget {
  const McSteps({super.key, required this.steps});

  final List<McStepData> steps;

  @override
  Widget build(BuildContext context) {
    final c = McColors.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (var i = 0; i < steps.length; i++) ...[
          _stepRow(context, c, i, steps[i], i < steps.length - 1),
        ],
      ],
    );
  }

  Widget _stepRow(
    BuildContext context,
    McColors c,
    int index,
    McStepData s,
    bool hasLine,
  ) {
    final isDone = s.state == McStepState.done;
    final isNow = s.state == McStepState.now;
    return IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 22,
            child: Column(
              children: [
                Container(
                  width: 22,
                  height: 22,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: isDone
                        ? c.grass
                        : isNow
                        ? c.grassSoft
                        : c.card2,
                    border: Border.all(
                      color: isDone
                          ? c.grass
                          : isNow
                          ? c.grass
                          : c.line,
                    ),
                    borderRadius: BorderRadius.circular(3),
                  ),
                  child: Text(
                    '${index + 1}'.padLeft(2, '0'),
                    style: McColors.mono.copyWith(
                      fontSize: 10.5,
                      color: isDone
                          ? c.onGrass
                          : isNow
                          ? c.grass
                          : c.muted,
                    ),
                  ),
                ),
                if (hasLine)
                  Expanded(child: Container(width: 1, color: c.line2)),
              ],
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Padding(
              padding: EdgeInsets.only(bottom: hasLine ? 16 : 0),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    s.title,
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                      color: isDone ? c.text2 : c.text,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    s.desc,
                    style: TextStyle(fontSize: 11, color: c.muted, height: 1.5),
                  ),
                  if (s.progress != null) ...[
                    const SizedBox(height: 5),
                    McSegBar(progress: s.progress!),
                  ],
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// 极淡像素网格背景（预览里 .bench::after）。
class McGridBackground extends StatelessWidget {
  const McGridBackground({super.key, required this.child, this.size = 16});

  final Widget child;
  final double size;

  @override
  Widget build(BuildContext context) {
    return CustomPaint(
      painter: _GridPainter(McColors.of(context).gridLine, size),
      child: child,
    );
  }
}

class _GridPainter extends CustomPainter {
  const _GridPainter(this.color, this.size);
  final Color color;
  final double size;

  @override
  void paint(Canvas canvas, Size s) {
    final paint = Paint()
      ..color = color
      ..strokeWidth = 1;
    for (double x = 0; x <= s.width; x += size) {
      canvas.drawLine(Offset(x, 0), Offset(x, s.height), paint);
    }
    for (double y = 0; y <= s.height; y += size) {
      canvas.drawLine(Offset(0, y), Offset(s.width, y), paint);
    }
  }

  @override
  bool shouldRepaint(covariant _GridPainter old) =>
      old.color != color || old.size != size;
}

/// 3×3 合成格（中间格放 mod）。
class McGrid9 extends StatelessWidget {
  const McGrid9({super.key, required this.filled, this.onTap, this.cell = 60});

  final bool filled;
  final VoidCallback? onTap;
  final double cell;

  @override
  Widget build(BuildContext context) {
    final c = McColors.of(context);
    return Container(
      padding: const EdgeInsets.all(5),
      decoration: BoxDecoration(
        color: c.card2,
        border: Border.all(color: c.line),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (var row = 0; row < 3; row++)
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (var col = 0; col < 3; col++)
                  _slot(context, c, row == 1 && col == 1),
              ],
            ),
        ],
      ),
    );
  }

  Widget _slot(BuildContext context, McColors c, bool center) {
    final active = center && filled;
    return InkWell(
      onTap: center ? onTap : null,
      borderRadius: BorderRadius.circular(3),
      child: Container(
        width: cell,
        height: cell,
        margin: const EdgeInsets.all(2),
        decoration: BoxDecoration(
          color: active ? c.grassSoft : c.shell,
          border: Border.all(
            color: active
                ? c.grassDeep
                : Theme.of(context).brightness == Brightness.dark
                ? const Color(0x22FFFFFF)
                : const Color(0x291A2420),
          ),
          borderRadius: BorderRadius.circular(3),
        ),
        child: active
            ? Icon(Icons.inventory_2_outlined, size: 26, color: c.grass)
            : null,
      ),
    );
  }
}

/// 产出格（预览里的 .result）。
class McResultSlot extends StatelessWidget {
  const McResultSlot({
    super.key,
    required this.label,
    this.ready = false,
    this.onTap,
    this.size = 116,
    this.icon = Icons.check_box_outlined,
  });

  final String label;
  final bool ready;
  final VoidCallback? onTap;
  final double size;
  final IconData icon;

  @override
  Widget build(BuildContext context) {
    final c = McColors.of(context);
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(6),
      child: Container(
        width: size,
        height: size,
        padding: const EdgeInsets.all(6),
        decoration: BoxDecoration(
          color: c.grassSoft,
          border: Border.all(color: c.grassDeep),
          borderRadius: BorderRadius.circular(6),
        ),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(icon, size: 30, color: ready ? c.grass : c.muted),
            const SizedBox(height: 6),
            Text(
              label,
              textAlign: TextAlign.center,
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 10.5, color: c.text2, height: 1.35),
            ),
          ],
        ),
      ),
    );
  }
}

/// 三个渐亮的箭头（预览里的 .bench-arrow）。
class McBenchArrow extends StatelessWidget {
  const McBenchArrow({super.key});

  @override
  Widget build(BuildContext context) {
    final c = McColors.of(context);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final opacity in [0.35, 0.65, 1.0])
          Container(
            margin: const EdgeInsets.symmetric(horizontal: 2),
            width: 7,
            height: 7,
            decoration: BoxDecoration(
              border: Border(
                right: BorderSide(
                  color: c.text2.withValues(alpha: opacity),
                  width: 2,
                ),
                top: BorderSide(
                  color: c.text2.withValues(alpha: opacity),
                  width: 2,
                ),
              ),
            ),
            transform: Matrix4.rotationZ(0.7854),
          ),
      ],
    );
  }
}

/// 品牌方块（2×2 像素草方块）。
class McBrandMark extends StatelessWidget {
  const McBrandMark({super.key, this.size = 22});

  final double size;

  @override
  Widget build(BuildContext context) {
    // 与软件图标（app_icon.ico / 圆角灰底 + 草方块 + 扳手）保持一致。
    return Image.asset(
      'assets/brand.png',
      width: size,
      height: size,
      filterQuality: FilterQuality.none,
      errorBuilder: (ctx, err, stack) => Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          color: McColors.of(context).grassDeep,
          borderRadius: BorderRadius.circular(4),
        ),
        child: Center(
          child: Text(
            '译',
            style: TextStyle(
              fontSize: size * 0.6,
              fontWeight: FontWeight.bold,
              color: McColors.of(context).onGrass,
            ),
          ),
        ),
      ),
    );
  }
}

/// 分组标题（侧栏 / 表单分区）。
class McSectionLabel extends StatelessWidget {
  const McSectionLabel(this.text, {super.key, this.compact = false});

  final String text;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: compact
          ? const EdgeInsets.only(bottom: 8)
          : const EdgeInsets.fromLTRB(8, 12, 8, 6),
      child: Text(
        text,
        style: TextStyle(
          fontSize: 10.5,
          letterSpacing: 1.4,
          color: McColors.of(context).muted,
        ),
      ),
    );
  }
}

/// 提示条（预览里的 .note）。
class McNote extends StatelessWidget {
  const McNote(this.text, {super.key, this.icon = Icons.info_outline});

  final String text;
  final IconData icon;

  @override
  Widget build(BuildContext context) {
    final c = McColors.of(context);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
      decoration: BoxDecoration(
        color: c.gold.withValues(alpha: 0.07),
        border: Border.all(color: c.gold.withValues(alpha: 0.3)),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 15, color: c.gold),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              text,
              style: TextStyle(fontSize: 12, color: c.gold, height: 1.6),
            ),
          ),
        ],
      ),
    );
  }
}

/// 空状态。
class McEmpty extends StatelessWidget {
  const McEmpty(this.text, {super.key, this.icon, this.child});

  final String text;
  final IconData? icon;
  final Widget? child;

  @override
  Widget build(BuildContext context) {
    final c = McColors.of(context);
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (icon != null) ...[
              Icon(icon, size: 44, color: c.muted.withValues(alpha: 0.55)),
              const SizedBox(height: 12),
            ],
            Text(
              text,
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 12.5, color: c.muted, height: 1.7),
            ),
            if (child != null) ...[const SizedBox(height: 14), child!],
          ],
        ),
      ),
    );
  }
}

/// 表头（预览里的 .table th）。
class McTableHead extends StatelessWidget {
  const McTableHead(this.columns, {super.key, this.flexes});

  final List<String> columns;
  final List<int>? flexes;

  @override
  Widget build(BuildContext context) {
    final c = McColors.of(context);
    return Container(
      height: 32,
      decoration: BoxDecoration(
        color: c.card2,
        border: Border(bottom: BorderSide(color: c.line)),
      ),
      child: Row(
        children: [
          for (var i = 0; i < columns.length; i++)
            Expanded(
              flex: flexes == null || i >= flexes!.length ? 1 : flexes![i],
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 14),
                child: Text(
                  columns[i],
                  style: TextStyle(
                    fontSize: 10.5,
                    letterSpacing: 0.8,
                    color: c.muted,
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// 日志行（自动解析 `[HH:mm:ss]` 前缀，按内容着色）。
class McLogLines extends StatelessWidget {
  const McLogLines(
    this.log, {
    super.key,
    this.maxLines = 120,
    this.expand = false,
  });

  final String log;
  final int maxLines;
  final bool expand;

  @override
  Widget build(BuildContext context) {
    final c = McColors.of(context);
    final lines = log
        .split('\n')
        .where((l) => l.trim().isNotEmpty)
        .take(maxLines)
        .toList(growable: false);
    if (lines.isEmpty) {
      return Align(
        alignment: Alignment.topLeft,
        child: Text('（暂无日志）', style: TextStyle(fontSize: 11.5, color: c.muted)),
      );
    }
    final body = ListView.builder(
      shrinkWrap: !expand,
      physics: expand ? null : const NeverScrollableScrollPhysics(),
      itemCount: lines.length,
      itemBuilder: (_, i) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 1.5),
        child: _line(context, c, lines[i]),
      ),
    );
    return body;
  }

  Widget _line(BuildContext context, McColors c, String raw) {
    final m = RegExp(r'^\[(\d{2}:\d{2}:\d{2})\]\s*(.*)$').firstMatch(raw);
    final time = m?.group(1) ?? '';
    final text = m?.group(2) ?? raw;
    Color color = c.text2;
    if (text.contains('✓') ||
        text.contains('完成') ||
        text.contains('成功') ||
        text.contains('已提取') ||
        text.contains('已应用')) {
      color = c.grass;
    } else if (text.contains('✗') ||
        text.contains('✘') ||
        text.contains('错误') ||
        text.contains('异常') ||
        text.contains('失败')) {
      // 失败/错误与警告分开：失败用红色，警告才用金色，语义一眼可分。
      color = c.red;
    } else if (text.contains('⚠') || text.contains('警告')) {
      color = c.gold;
    }
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (time.isNotEmpty) ...[
          SizedBox(
            width: 62,
            child: Text(
              time,
              style: McColors.mono.copyWith(fontSize: 11, color: c.muted),
            ),
          ),
          const SizedBox(width: 9),
        ],
        Expanded(
          child: Text(
            text,
            style: TextStyle(fontSize: 11.5, color: color, height: 1.55),
          ),
        ),
      ],
    );
  }
}

/// 指标条（预览里的 .kpis）。
class McKpiStrip extends StatelessWidget {
  const McKpiStrip({super.key, required this.items});

  final List<(String, String, String)> items; // (标签, 数值, 单位)

  @override
  Widget build(BuildContext context) {
    final c = McColors.of(context);
    return Container(
      decoration: BoxDecoration(
        color: c.card,
        border: Border.all(color: c.line),
        borderRadius: BorderRadius.circular(McShapeTheme.of(context)),
        boxShadow: mcCardShadow(Theme.of(context).brightness),
      ),
      clipBehavior: Clip.antiAlias,
      child: Row(
        children: [
          for (var i = 0; i < items.length; i++) ...[
            if (i > 0) Container(width: 1, height: 56, color: c.line2),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 13,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      items[i].$1,
                      style: TextStyle(fontSize: 10.5, color: c.muted),
                    ),
                    const SizedBox(height: 5),
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.baseline,
                      textBaseline: TextBaseline.alphabetic,
                      children: [
                        Text(
                          items[i].$2,
                          style: TextStyle(
                            fontSize: 20,
                            fontWeight: FontWeight.w600,
                            color: c.text,
                          ),
                        ),
                        if (items[i].$3.isNotEmpty) ...[
                          const SizedBox(width: 3),
                          Text(
                            items[i].$3,
                            style: TextStyle(fontSize: 11, color: c.muted),
                          ),
                        ],
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// 横向步骤条：借鉴 MinecraftModsLocalizer 的「扫描→翻译→导出」流程感。
/// activeIndex 为当前步骤（0 起），之前的显示完成态，之后显示待办态。
/// 紧凑排布在工具栏下方，让线性工作流有先后感，而不是一堆平铺按钮。
class McStepper extends StatelessWidget {
  const McStepper({
    super.key,
    required this.labels,
    required this.activeIndex,
    this.doneCount = 0,
  });

  final List<String> labels;
  final int activeIndex;

  /// 已完成步骤数（可选，>0 时在步骤下方显示进度点）。
  final int doneCount;

  @override
  Widget build(BuildContext context) {
    final c = McColors.of(context);
    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 24, vertical: 10),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 11),
      decoration: BoxDecoration(
        color: c.card,
        border: Border.all(color: c.line),
        borderRadius: BorderRadius.circular(McShapeTheme.of(context)),
        boxShadow: mcCardShadow(Theme.of(context).brightness),
      ),
      child: Row(
        children: [
          for (var i = 0; i < labels.length; i++) ...[
            if (i > 0)
              Expanded(
                child: Container(
                  height: 2,
                  margin: const EdgeInsets.symmetric(horizontal: 8),
                  color: i <= activeIndex ? c.grass : c.line,
                ),
              ),
            _stepNode(c, i, labels[i]),
          ],
        ],
      ),
    );
  }

  Widget _stepNode(McColors c, int i, String label) {
    final done = i < activeIndex;
    final now = i == activeIndex;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        AnimatedContainer(
          duration: const Duration(milliseconds: 180),
          width: 22,
          height: 22,
          decoration: BoxDecoration(
            color: done
                ? c.grass
                : now
                ? c.grass.withValues(alpha: 0.16)
                : c.card2,
            shape: BoxShape.circle,
            border: Border.all(
              color: done || now ? c.grass : c.line,
              width: now ? 2 : 1,
            ),
          ),
          child: Center(
            child: done
                ? Icon(Icons.check, size: 13, color: c.onGrass)
                : Text(
                    '${i + 1}',
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                      color: now ? c.grass : c.muted,
                    ),
                  ),
          ),
        ),
        const SizedBox(width: 7),
        Text(
          label,
          style: TextStyle(
            fontSize: 12,
            fontWeight: now ? FontWeight.w700 : FontWeight.normal,
            color: done
                ? c.text2
                : now
                ? c.text
                : c.muted,
          ),
        ),
      ],
    );
  }
}
