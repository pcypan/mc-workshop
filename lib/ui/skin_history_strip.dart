/// 撤销历史缩略图条：把每一步像素快照画成 64×64 小图，点一下回到那一步。
///
/// 两个编辑页共用：传入「旧→新」的快照列表（最后一项通常是当前状态），
/// 点非末尾项由调用方恢复到对应历史。
library;

import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';

import 'theme.dart';

class SkinHistoryStrip extends StatelessWidget {
  const SkinHistoryStrip({
    super.key,
    required this.snapshots,
    this.onSelect,
    this.bufferHeight = 64,
    this.height = 40,
  });

  /// 旧 → 新排列的像素快照（64×64×4 RGBA）。最后一项视为当前。
  final List<Uint8List> snapshots;

  /// 点某张缩略图；下标与 [snapshots] 对应。
  final void Function(int index)? onSelect;

  /// 快照有效行数：皮肤 64、披风 32。
  final int bufferHeight;
  final double height;

  @override
  Widget build(BuildContext context) {
    final c = McColors.of(context);
    if (snapshots.isEmpty) return const SizedBox.shrink();
    final current = snapshots.length - 1;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(Icons.history, size: 14, color: c.muted),
            const SizedBox(width: 6),
            Text('历史（点缩略图回到那一步）',
                style: TextStyle(fontSize: 11, color: c.muted)),
          ],
        ),
        const SizedBox(height: 6),
        SizedBox(
          height: height,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            itemCount: snapshots.length,
            separatorBuilder: (_, _) => const SizedBox(width: 6),
            itemBuilder: (ctx, i) {
              final isCurrent = i == current;
              return Tooltip(
                message: isCurrent ? '当前' : '回到第 ${i + 1} 步',
                child: InkWell(
                  key: Key('history_thumb_$i'),
                  onTap: onSelect == null ? null : () => onSelect!(i),
                  borderRadius: BorderRadius.circular(4),
                  child: Container(
                    width: height,
                    height: height,
                    decoration: BoxDecoration(
                      color: c.card2,
                      borderRadius: BorderRadius.circular(4),
                      border: Border.all(
                        color: isCurrent ? c.diamond : c.line,
                        width: isCurrent ? 2 : 1,
                      ),
                    ),
                    child: CustomPaint(
                      painter: _HistoryThumbPainter(
                        pixels: snapshots[i],
                        bufferHeight: bufferHeight,
                        checkerA: c.card,
                        checkerB: c.card2,
                      ),
                    ),
                  ),
                ),
              );
            },
          ),
        ),
      ],
    );
  }
}

class _HistoryThumbPainter extends CustomPainter {
  _HistoryThumbPainter({
    required this.pixels,
    required this.bufferHeight,
    required this.checkerA,
    required this.checkerB,
  });

  final Uint8List pixels;
  final int bufferHeight;
  final Color checkerA;
  final Color checkerB;

  @override
  void paint(Canvas canvas, Size size) {
    final rows = bufferHeight.clamp(1, 64);
    final cell = size.width / 64;
    final cellY = size.height / rows;
    final p = Paint()..isAntiAlias = false;
    for (var y = 0; y < rows; y++) {
      for (var x = 0; x < 64; x++) {
        final i = (y * 64 + x) * 4;
        if (i + 3 >= pixels.length) continue;
        final a = pixels[i + 3];
        if (a == 0) {
          if (((x ~/ 4) + (y ~/ 4)) % 2 == 0) continue;
          p.color = checkerB;
        } else {
          p.color = Color.fromARGB(a, pixels[i], pixels[i + 1], pixels[i + 2]);
        }
        canvas.drawRect(Rect.fromLTWH(x * cell, y * cellY, cell, cellY), p);
      }
    }
  }

  @override
  bool shouldRepaint(covariant _HistoryThumbPainter old) =>
      old.pixels != pixels ||
      old.bufferHeight != bufferHeight ||
      old.checkerA != checkerA ||
      old.checkerB != checkerB;
}
