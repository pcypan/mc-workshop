part of 'manual_skin_painter_page.dart';

/// 画布绘制：像素块 + 网格线 + 聚焦框 + 形状/选区/替换预览 + 缩放平移。
class _SkinCanvasPainter extends CustomPainter {
  _SkinCanvasPainter({
    required this.pixels,
    required this.region,
    required this.gridLine,
    required this.focusRing,
    this.bufferHeight = 64,
    this.zoom = 1.0,
    this.pan = Offset.zero,
    this.shapeStart,
    this.shapeEnd,
    this.shapeTool = PaintTool.brush,
    this.shapeColor = const Color(0xFF3A6EA5),
    this.mirrorAxisX,
    this.selectionMask,
    this.previewMask,
    this.previewColor,
    this.selStart,
    this.selEnd,
    this.lassoPoints = const [],
    this.hoverCell,
    this.layerView = 0,
    this.showSeams = false,
    this.showOuterOnlySkin = true,
    this.ghostCell,
    this.ghostData,
    this.ghostColor = const Color(0xFF3A6EA5),
    this.traceImage,
    this.traceOpacity = 0.35,
    this.traceFlip = false,
    this.traceDest,
    this.traceClip,
  });

  final Uint8List pixels;
  final PaintRegion? region;
  final Color gridLine;
  final Color focusRing;
  final int bufferHeight;
  final double zoom;
  final Offset pan;

  /// 形状预览的起止点（网格坐标）。
  final (int, int)? shapeStart;
  final (int, int)? shapeEnd;
  final PaintTool shapeTool;
  final Color shapeColor;

  /// 镜像轴所在的网格 x（可含 .5），null 表示不画轴线。
  final double? mirrorAxisX;

  final Uint8List? selectionMask;
  final Uint8List? previewMask;
  final Color? previewColor;
  final (int, int)? selStart;
  final (int, int)? selEnd;
  final List<(int, int)> lassoPoints;
  final (int, int)? hoverCell;
  final int layerView; // 0 全部 / 1 内层 / 2 外层
  final bool showSeams;
  final bool showOuterOnlySkin;
  final (int, int)? ghostCell;
  final _PartDragData? ghostData;
  final Color ghostColor;

  /// 描摹底图：画在棋盘底之上、像素层之下，不参与任何像素运算。
  final ui.Image? traceImage;
  final double traceOpacity;
  final bool traceFlip;
  final Rect? traceDest;
  final Rect? traceClip;

  bool _isOuterCell(int x, int y) {
    for (final v in kOuterBlocks.values) {
      final xx = v[0], yy = v[1];
      final ww = 2 * v[2] + 2 * v[3];
      final hh = v[3] + v[4];
      if (x >= xx && x < xx + ww && y >= yy && y < yy + hh) return true;
    }
    return false;
  }

  @override
  void paint(Canvas canvas, Size size) {
    final r = region;
    final viewX = r?.x ?? 0;
    final viewY = r?.y ?? 0;
    final viewW = r?.w ?? 64;
    final viewH = r?.h ?? bufferHeight;

    final baseCellX = size.width / viewW;
    final baseCellY = size.height / viewH;
    final cell = baseCellX * zoom;
    final cellY = baseCellY * zoom;
    final originX = -(viewW * baseCellX * (zoom - 1)) / 2 + pan.dx;
    final originY = -(viewH * baseCellY * (zoom - 1)) / 2 + pan.dy;

    // 透明棋盘底，才能看清「哪里是空的」。
    final checker = Paint();
    final cw = baseCellX * 2;
    for (var y = 0; y < viewH; y += 2) {
      for (var x = 0; x < viewW; x += 2) {
        checker.color = ((x ~/ 2 + y ~/ 2) % 2 == 0)
            ? const Color(0xFF2A2A2E)
            : const Color(0xFF1E1E22);
        canvas.drawRect(
          Rect.fromLTWH(x * baseCellX, y * baseCellY, cw, baseCellY * 2),
          checker,
        );
      }
    }

    canvas.save();
    canvas.clipRect(Offset.zero & size);

    // 描摹底图：夹在棋盘底和像素之间，且裁在当前视图范围内。
    // 位置由外面算好传进来（traceDest），这里只负责画和翻转——画布 painter
    // 里再算一遍缩放/平移，必然和交互层算出两个不同结果。
    final trace = traceImage;
    final dest = traceDest;
    if (trace != null && dest != null && traceOpacity > 0.01) {
      final clip = traceClip ?? (Offset.zero & size);
      canvas.save();
      canvas.clipRect(clip);
      final paint = Paint()
        ..filterQuality = FilterQuality.none
        ..color = Color.fromRGBO(255, 255, 255, traceOpacity);
      if (traceFlip) {
        canvas.translate(dest.center.dx * 2, 0);
        canvas.scale(-1, 1);
      }
      canvas.drawImageRect(
        trace,
        Rect.fromLTWH(0, 0, trace.width.toDouble(), trace.height.toDouble()),
        dest,
        paint,
      );
      canvas.restore();
    }

    bool visibleCell(int gx, int gy) {
      if (!showOuterOnlySkin) return true;
      if (layerView == 0) return true;
      final outer = _isOuterCell(gx, gy);
      return layerView == 1 ? !outer : outer;
    }

    Rect cellRect(int gx, int gy) => Rect.fromLTWH(
          originX + (gx - viewX) * cell,
          originY + (gy - viewY) * cellY,
          cell,
          cellY,
        );

    // 像素。
    final p = Paint()..isAntiAlias = false;
    for (var y = 0; y < viewH; y++) {
      for (var x = 0; x < viewW; x++) {
        final gx = viewX + x, gy = viewY + y;
        if (gx >= 64 || gy >= bufferHeight) continue;
        if (!visibleCell(gx, gy)) continue;
        final i = (gy * 64 + gx) * 4;
        if (pixels[i + 3] == 0) continue;
        p.color = Color.fromARGB(
          pixels[i + 3],
          pixels[i],
          pixels[i + 1],
          pixels[i + 2],
        );
        canvas.drawRect(cellRect(gx, gy), p);
      }
    }

    // 按色系替换预览高亮。
    final pm = previewMask;
    final pc = previewColor;
    if (pm != null && pc != null) {
      final fill = Paint()
        ..color = pc.withValues(alpha: 0.5)
        ..isAntiAlias = false;
      final edge = Paint()
        ..color = const Color(0xFFFFFFFF).withValues(alpha: 0.85)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.0
        ..isAntiAlias = false;
      bool inMask(int ax, int ay) =>
          ax >= 0 &&
          ay >= 0 &&
          ax < 64 &&
          ay < bufferHeight &&
          pm[ay * 64 + ax] != 0;
      for (var y = 0; y < viewH; y++) {
        for (var x = 0; x < viewW; x++) {
          final gx = viewX + x, gy = viewY + y;
          if (gx >= 64 || gy >= bufferHeight) continue;
          if (!visibleCell(gx, gy) || pm[gy * 64 + gx] == 0) continue;
          final rect = cellRect(gx, gy);
          canvas.drawRect(rect, fill);
          if (!inMask(gx, gy - 1)) {
            canvas.drawLine(rect.topLeft, rect.topRight, edge);
          }
          if (!inMask(gx, gy + 1)) {
            canvas.drawLine(rect.bottomLeft, rect.bottomRight, edge);
          }
          if (!inMask(gx - 1, gy)) {
            canvas.drawLine(rect.topLeft, rect.bottomLeft, edge);
          }
          if (!inMask(gx + 1, gy)) {
            canvas.drawLine(rect.topRight, rect.bottomRight, edge);
          }
        }
      }
    }

    // 选区高亮与边界。
    final sel = selectionMask;
    if (sel != null) {
      final fill = Paint()
        ..color = focusRing.withValues(alpha: 0.22)
        ..isAntiAlias = false;
      final edge = Paint()
        ..color = focusRing
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.4
        ..isAntiAlias = false;
      bool inSel(int ax, int ay) =>
          ax >= 0 &&
          ay >= 0 &&
          ax < 64 &&
          ay < bufferHeight &&
          sel[ay * 64 + ax] != 0;
      for (var y = 0; y < viewH; y++) {
        for (var x = 0; x < viewW; x++) {
          final gx = viewX + x, gy = viewY + y;
          if (gx >= 64 || gy >= bufferHeight) continue;
          if (sel[gy * 64 + gx] == 0) continue;
          final rect = cellRect(gx, gy);
          canvas.drawRect(rect, fill);
          if (!inSel(gx, gy - 1)) {
            canvas.drawLine(rect.topLeft, rect.topRight, edge);
          }
          if (!inSel(gx, gy + 1)) {
            canvas.drawLine(rect.bottomLeft, rect.bottomRight, edge);
          }
          if (!inSel(gx - 1, gy)) {
            canvas.drawLine(rect.topLeft, rect.bottomLeft, edge);
          }
          if (!inSel(gx + 1, gy)) {
            canvas.drawLine(rect.topRight, rect.bottomRight, edge);
          }
        }
      }
    }

    // UV 接缝提示。
    if (showSeams) {
      final seam = Paint()
        ..color = focusRing.withValues(alpha: 0.65)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1;
      void strokeGridRect(int gx, int gy, int w, int h) {
        final rect = Rect.fromLTWH(
          originX + (gx - viewX) * cell,
          originY + (gy - viewY) * cellY,
          w * cell,
          h * cellY,
        );
        canvas.drawRect(rect, seam);
      }

      for (final reg in kBaseRegions) {
        strokeGridRect(reg.x, reg.y, reg.w, reg.h);
      }
      if (showOuterOnlySkin) {
        final outerPaint = Paint()
          ..color = const Color(0xFF6FCF97).withValues(alpha: 0.65)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1;
        for (final v in kOuterBlocks.values) {
          final rect = Rect.fromLTWH(
            originX + (v[0] - viewX) * cell,
            originY + (v[1] - viewY) * cellY,
            (2 * v[2] + 2 * v[3]) * cell,
            (v[3] + v[4]) * cellY,
          );
          canvas.drawRect(rect, outerPaint);
        }
      }
    }

    // 网格：格子足够大时才画，否则糊成一片。
    if (cell >= 5) {
      final g = Paint()
        ..color = gridLine
        ..strokeWidth = 0.6;
      for (var x = 0; x <= viewW; x++) {
        final px = originX + x * cell;
        canvas.drawLine(
            Offset(px, originY), Offset(px, originY + viewH * cellY), g);
      }
      for (var y = 0; y <= viewH; y++) {
        final py = originY + y * cellY;
        canvas.drawLine(
            Offset(originX, py), Offset(originX + viewW * cell, py), g);
      }
    }

    // 镜像轴线：让用户明确知道对称是绕哪条线做的。
    final axis = mirrorAxisX;
    if (axis != null) {
      final ax = originX + (axis - viewX) * cell;
      final a = Paint()
        ..color = focusRing.withValues(alpha: 0.55)
        ..strokeWidth = 1
        ..style = PaintingStyle.stroke;
      for (var y = originY; y < originY + viewH * cellY; y += 6) {
        canvas.drawLine(
            Offset(ax, y),
            Offset(ax, (y + 3).clamp(originY, originY + viewH * cellY)),
            a);
      }
    }

    // 形状预览：半透明描出即将落笔的区域。
    final s = shapeStart;
    final e = shapeEnd;
    if (s != null && e != null && shapeTool.isShape) {
      final pv = Paint()
        ..color = shapeColor.withValues(alpha: 0.85)
        ..isAntiAlias = false;
      final ghost = Paint()
        ..color = shapeColor.withValues(alpha: 0.30)
        ..isAntiAlias = false;

      double gxOf(int gx) => originX + (gx - viewX) * cell;
      double gyOf(int gy) => originY + (gy - viewY) * cellY;

      switch (shapeTool) {
        case PaintTool.line:
          _paintPreviewLine(canvas, pv, s, e, gxOf, gyOf, cell, cellY);
        case PaintTool.rect:
        case PaintTool.filledRect:
          final left = s.$1 < e.$1 ? s.$1 : e.$1;
          final right = s.$1 < e.$1 ? e.$1 : s.$1;
          final top = s.$2 < e.$2 ? s.$2 : e.$2;
          final bottom = s.$2 < e.$2 ? e.$2 : s.$2;
          final rect = Rect.fromLTWH(
            gxOf(left),
            gyOf(top),
            (right - left + 1) * cell,
            (bottom - top + 1) * cellY,
          );
          if (shapeTool == PaintTool.filledRect) {
            canvas.drawRect(rect, ghost);
          }
          final stroke = Paint()
            ..color = shapeColor.withValues(alpha: 0.9)
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.5;
          canvas.drawRect(rect, stroke);
        default:
          break;
      }
    }

    // 拖拽中的矩形选区 / 套索预览。
    if (selStart != null && selEnd != null && shapeTool == PaintTool.select) {
      final left = selStart!.$1 < selEnd!.$1 ? selStart!.$1 : selEnd!.$1;
      final top = selStart!.$2 < selEnd!.$2 ? selStart!.$2 : selEnd!.$2;
      final right = selStart!.$1 < selEnd!.$1 ? selEnd!.$1 : selStart!.$1;
      final bottom = selStart!.$2 < selEnd!.$2 ? selEnd!.$2 : selStart!.$2;
      final rect = Rect.fromLTWH(
        originX + (left - viewX) * cell,
        originY + (top - viewY) * cellY,
        (right - left + 1) * cell,
        (bottom - top + 1) * cellY,
      );
      final paint = Paint()
        ..color = focusRing
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.5;
      canvas.drawRect(rect, paint);
    } else if (lassoPoints.length > 1) {
      final path = Path();
      final first = lassoPoints.first;
      path.moveTo(originX + (first.$1 - viewX + 0.5) * cell,
          originY + (first.$2 - viewY + 0.5) * cellY);
      for (final pt in lassoPoints.skip(1)) {
        path.lineTo(originX + (pt.$1 - viewX + 0.5) * cell,
            originY + (pt.$2 - viewY + 0.5) * cellY);
      }
      if (lassoPoints.length > 2) path.close();
      canvas.drawPath(
        path,
        Paint()
          ..color = focusRing
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.5,
      );
    }

    // 悬停光标格。
    final hc = hoverCell;
    if (hc != null && hc.$1 >= viewX && hc.$1 < viewX + viewW && hc.$2 >= viewY && hc.$2 < viewY + viewH) {
      final rect = cellRect(hc.$1, hc.$2);
      canvas.drawRect(
        rect,
        Paint()
          ..color = const Color(0xFFFFFFFF)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.2,
      );
    }

    // 拖放部件幽灵预览。
    final gc = ghostCell;
    final gd = ghostData;
    if (gc != null) {
      final marker = cellRect(gc.$1, gc.$2);
      canvas.drawRect(
        marker,
        Paint()
          ..color = focusRing.withValues(alpha: 0.35)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.5,
      );
    }
    if (gc != null && gd?.part != null) {
      final part = gd!.part!;
      final ax = (gc.$1 - part.w ~/ 2).clamp(0, 63);
      final ay = (gc.$2 - part.h ~/ 2).clamp(0, 63);
      final colored = recolorPart(part, ghostColor.toARGB32());
      final ghostPaint = Paint()..isAntiAlias = false;
      for (var y = 0; y < part.h; y++) {
        for (var x = 0; x < part.w; x++) {
          final o = (y * part.w + x) * 4;
          if (colored[o + 3] == 0) continue;
          ghostPaint.color = Color.fromARGB(
            150,
            colored[o],
            colored[o + 1],
            colored[o + 2],
          );
          final gx = ax + x, gy = ay + y;
          if (gx >= 64 || gy >= bufferHeight) continue;
          canvas.drawRect(
            Rect.fromLTWH(
              originX + (gx - viewX) * cell,
              originY + (gy - viewY) * cellY,
              cell,
              cellY,
            ),
            ghostPaint,
          );
        }
      }
    }

    // 聚焦框。
    if (r != null) {
      final f = Paint()
        ..color = focusRing
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.5;
      canvas.drawRect(
        Rect.fromLTWH(1, 1, size.width - 2, size.height - 2),
        f,
      );
    }

    canvas.restore();
  }

  /// 直线预览：用和 Bresenham 一致的走法画方块。
  void _paintPreviewLine(
    Canvas canvas,
    Paint pv,
    (int, int) a,
    (int, int) b,
    double Function(int) gxOf,
    double Function(int) gyOf,
    double cell,
    double cellY,
  ) {
    var x0 = a.$1, y0 = a.$2;
    final x1 = b.$1, y1 = b.$2;
    final dx = (x1 - x0).abs();
    final dy = -(y1 - y0).abs();
    final sx = x0 < x1 ? 1 : -1;
    final sy = y0 < y1 ? 1 : -1;
    var err = dx + dy;
    var guard = 0;
    while (guard++ < 4096) {
      pv.color = shapeColor.withValues(alpha: 0.85);
      canvas.drawRect(
        Rect.fromLTWH(gxOf(x0), gyOf(y0), cell, cellY),
        pv,
      );
      if (x0 == x1 && y0 == y1) break;
      final e2 = 2 * err;
      if (e2 >= dy) {
        err += dy;
        x0 += sx;
      }
      if (e2 <= dx) {
        err += dx;
        y0 += sy;
      }
    }
  }

  @override
  bool shouldRepaint(covariant _SkinCanvasPainter old) =>
      old.pixels != pixels ||
      old.region != region ||
      old.zoom != zoom ||
      old.pan != pan ||
      old.shapeStart != shapeStart ||
      old.shapeEnd != shapeEnd ||
      old.shapeTool != shapeTool ||
      old.mirrorAxisX != mirrorAxisX ||
      old.selectionMask != selectionMask ||
      old.previewMask != previewMask ||
      old.previewColor != previewColor ||
      old.selStart != selStart ||
      old.selEnd != selEnd ||
      old.lassoPoints != lassoPoints ||
      old.hoverCell != hoverCell ||
      old.layerView != layerView ||
      old.showSeams != showSeams ||
      old.showOuterOnlySkin != showOuterOnlySkin ||
      old.ghostCell != ghostCell ||
      old.ghostData != ghostData ||
      old.ghostColor != ghostColor;
}

/// 部件缩略图：按模板 + 当前画笔色直接画像素格，不编码 PNG。
class _PartThumbPainter extends CustomPainter {
  _PartThumbPainter({required this.part, required this.color, required this.mirror});

  final SkinPart part;
  final int color;
  final bool mirror;

  @override
  void paint(Canvas canvas, Size size) {
    // 等比居中：4×12 这类竖长部件若按宽度铺满会被高度裁掉，缩略图几乎不可见。
    final cell = size.width / part.w < size.height / part.h
        ? size.width / part.w
        : size.height / part.h;
    final offX = (size.width - cell * part.w) / 2;
    final offY = (size.height - cell * part.h) / 2;
    final hsl = HSLColor.fromColor(Color(color));
    for (var y = 0; y < part.h; y++) {
      for (var x = 0; x < part.w; x++) {
        final p = part.pixels[y * part.w + x];
        if (p.transparent) continue;
        final px = mirror ? part.w - 1 - x : x;
        final c = _thumbColor(hsl, p);
        canvas.drawRect(
          Rect.fromLTWH(offX + px * cell, offY + y * cell, cell + 0.5, cell + 0.5),
          Paint()..color = c,
        );
      }
    }
  }

  @override
  bool shouldRepaint(covariant _PartThumbPainter old) =>
      old.part != part || old.color != color || old.mirror != mirror;
}

/// 缩略图着色：以画笔色为基调叠加部件的相对明度/色相/饱和偏移。
///
/// 画笔若为中性色（s≈0）或接近纯白（l≈1），照搬 recolor 公式会让所有像素
/// 塌成同一个白/灰色，缩略图看不出形状。这里给饱和与明度留一个可辨下限，
/// 让"深色描边 + 亮部"的层次在缩略图里依然看得见（仅影响缩略图，不影响贴入）。
Color _thumbColor(HSLColor base, SkinPartPixel p) {
  final sat = base.saturation < 0.18 ? 0.35 : base.saturation;
  final lum = base.lightness > 0.85
      ? 0.55
      : (base.lightness < 0.15 ? 0.30 : base.lightness);
  return HSLColor.fromAHSL(
    1.0,
    (base.hue + p.h + 360) % 360,
    (sat * p.s).clamp(0.0, 1.0),
    (lum + p.l * 0.12).clamp(0.06, 0.94),
  ).toColor();
}

/// 联动壳缩略图：画一个面的模板 + 当前画笔色（kit 六面共用一套基色）。
class _KitThumbPainter extends CustomPainter {
  _KitThumbPainter({
    required this.face,
    required this.pixels,
    required this.color,
  });

  final KitFace face;
  final List<SkinPartPixel> pixels;
  final int color;

  @override
  void paint(Canvas canvas, Size size) {
    // 等比居中，与 _PartThumbPainter 一致。
    final cell = size.width / face.w < size.height / face.h
        ? size.width / face.w
        : size.height / face.h;
    final offX = (size.width - cell * face.w) / 2;
    final offY = (size.height - cell * face.h) / 2;
    final hsl = HSLColor.fromColor(Color(color));
    for (var y = 0; y < face.h; y++) {
      for (var x = 0; x < face.w; x++) {
        final p = pixels[y * face.w + x];
        if (p.transparent) continue;
        final c = _thumbColor(hsl, p);
        canvas.drawRect(
          Rect.fromLTWH(offX + x * cell, offY + y * cell, cell + 0.5, cell + 0.5),
          Paint()..color = c,
        );
      }
    }
  }

  @override
  bool shouldRepaint(covariant _KitThumbPainter old) =>
      old.face != face || old.pixels != pixels || old.color != color;
}

/// 部件候选网格：每行 4~5 个，超出高度纵向滚动。
///
/// 部件扩到每类 40 款后，单行横向货架太长；改成网格后一屏能看到更多、
/// 推荐高亮对比更直观。第 0 格是"无"取消项，由 itemBuilder 负责。
/// [layoutKey] 变化时（切模式/类别/壳名）滚动位置归零，避免停在空白区。
class _PartGrid extends StatefulWidget {
  const _PartGrid({
    required this.layoutKey,
    required this.itemCount,
    required this.itemBuilder,
  });

  final Object layoutKey;
  final int itemCount;
  final Widget Function(BuildContext, int) itemBuilder;

  @override
  State<_PartGrid> createState() => _PartGridState();
}

class _PartGridState extends State<_PartGrid> {
  final ScrollController _ctrl = ScrollController();

  @override
  void didUpdateWidget(covariant _PartGrid oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.layoutKey != widget.layoutKey && _ctrl.hasClients) {
      _ctrl.jumpTo(0);
    }
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (ctx, cons) {
      const cellW = 68.0;
      const cellH = 72.0;
      const gap = 6.0;
      // 每行 4~5 个：窄屏至少 4 列，宽屏最多 5 列。
      // 用户要的是「一行排开看得更多」，2 列太窄要滚很久才翻完 40 款。
      final cols = (cons.maxWidth / (cellW + gap)).floor().clamp(4, 5);
      final rows = (widget.itemCount / cols).ceil();
      // 最多显示 5 行，超出纵向滚动；行数不足时按实际高度收缩。
      final shownRows = rows < 5 ? rows : 5;
      final gridH = (shownRows * (cellH + gap)).toDouble();
      // 关键：Wrap 按传入宽度排布，必须把宽度限制为 cols 列，否则它会用满
      // cons.maxWidth 排成 8-9 列，行数与 cols 脱节、也没有纵向滚动。
      final gridW = (cols * (cellW + gap) - gap).toDouble();
      return WheelScrollView(
        axis: Axis.vertical,
        extent: gridH,
        controller: _ctrl,
        thumbVisibility: rows > shownRows,
        scrollKey: const Key('manual_part_shelf'),
        child: SizedBox(
          width: gridW,
          child: Wrap(
            spacing: gap,
            runSpacing: gap,
            children: [
              for (var i = 0; i < widget.itemCount; i++)
                SizedBox(
                  width: cellW,
                  height: cellH,
                  child: widget.itemBuilder(ctx, i),
                ),
            ],
          ),
        ),
      );
    });
  }
}
