// 编辑画布画笔（顶层 CustomPainter）。
part of 'skin_editor_page.dart';

/// 编辑画布：像素 + 网格 + 聚焦框 + 源色高亮圈。
class _EditorCanvasPainter extends CustomPainter {
  _EditorCanvasPainter({
    required this.pixels,
    required this.region,
    required this.gridLine,
    required this.focusRing,
    this.bufferHeight = 64,
    this.sourceColor,
    this.previewMask,
    this.previewColor,
  });

  final Uint8List? pixels;
  final PaintRegion? region;
  final Color gridLine;
  final Color focusRing;
  final int bufferHeight;
  final Color? sourceColor;

  /// 换色预览掩码（64×64，1=将替换）。
  final Uint8List? previewMask;
  final Color? previewColor;

  @override
  void paint(Canvas canvas, Size size) {
    final r = region;
    final viewX = r?.x ?? 0;
    final viewY = r?.y ?? 0;
    final viewW = r?.w ?? 64;
    final viewH = r?.h ?? bufferHeight;
    final cell = size.width / viewW;
    final cellY = size.height / viewH;

    // 透明棋盘底。
    final checker = Paint();
    for (var y = 0; y < viewH; y += 2) {
      for (var x = 0; x < viewW; x += 2) {
        checker.color = ((x ~/ 2 + y ~/ 2) % 2 == 0)
            ? const Color(0xFF2A2A2E)
            : const Color(0xFF1E1E22);
        canvas.drawRect(
            Rect.fromLTWH(x * cell, y * cellY, cell * 2, cellY * 2), checker);
      }
    }

    final p = Paint()..isAntiAlias = false;
    final px = pixels;
    if (px != null) {
      for (var y = 0; y < viewH; y++) {
        for (var x = 0; x < viewW; x++) {
          final gx = viewX + x, gy = viewY + y;
          if (gx >= 64 || gy >= bufferHeight) continue;
          final i = (gy * 64 + gx) * 4;
          if (px[i + 3] == 0) continue;
          p.color = Color.fromARGB(px[i + 3], px[i], px[i + 1], px[i + 2]);
          canvas.drawRect(
              Rect.fromLTWH(x * cell, y * cellY, cell, cellY), p);
        }
      }
    }

    // 换色预览高亮：半透明盖目标色，并在掩码边界描白边。
    final pm = previewMask;
    final pc = previewColor;
    if (pm != null && pc != null) {
      final fill = Paint()
        ..color = pc.withValues(alpha: 0.55)
        ..isAntiAlias = false;
      final edge = Paint()
        ..color = const Color(0xFFFFFFFF).withValues(alpha: 0.9)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.0
        ..isAntiAlias = false;
      for (var y = 0; y < viewH; y++) {
        for (var x = 0; x < viewW; x++) {
          final gx = viewX + x, gy = viewY + y;
          if (gx >= 64 || gy >= bufferHeight) continue;
          if (pm[gy * 64 + gx] == 0) continue;
          final rect =
              Rect.fromLTWH(x * cell, y * cellY, cell, cellY);
          canvas.drawRect(rect, fill);
          bool inMask(int ax, int ay) =>
              ax >= 0 &&
              ay >= 0 &&
              ax < 64 &&
              ay < bufferHeight &&
              pm[ay * 64 + ax] != 0;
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

    if (cell >= 5) {
      final g = Paint()
        ..color = gridLine
        ..strokeWidth = 0.6;
      for (var x = 1; x < viewW; x++) {
        canvas.drawLine(Offset(x * cell, 0), Offset(x * cell, size.height), g);
      }
      for (var y = 1; y < viewH; y++) {
        canvas.drawLine(Offset(0, y * cellY), Offset(size.width, y * cellY), g);
      }
    }
    if (r != null) {
      final f = Paint()
        ..color = focusRing
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.5;
      canvas.drawRect(
          Rect.fromLTWH(1, 1, size.width - 2, size.height - 2), f);
    }
  }

  @override
  bool shouldRepaint(covariant _EditorCanvasPainter old) =>
      old.pixels != pixels ||
      old.region != region ||
      old.bufferHeight != bufferHeight ||
      old.sourceColor != sourceColor ||
      old.previewMask != previewMask ||
      old.previewColor != previewColor;
}
