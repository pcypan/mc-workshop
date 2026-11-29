/// 皮肤预览：把 64×64 / 64×128 / 64×32 贴图拼成 Minecraft 小人（正面/背面）。
///
/// 供皮肤管理页的卡片与弹窗共用。UV 分区是纯函数，便于单测；
/// 图片解码带缓存，按文件修改时间区分，重新导入同名文件也会刷新。
library;

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show rootBundle;

import '../launcher/skin_service.dart';
import 'theme.dart';

/// 小人逻辑画布尺寸（未乘显示缩放）：宽 80、高 160。
const double kFigureWidth = 80;
const double kFigureHeight = 160;
const double _kUnit = 5;

/// 一块身体分区：贴图源坐标 + 画布目标坐标（均为逻辑像素）。
class SkinFigurePart {
  const SkinFigurePart(this.sx, this.sy, this.sw, this.sh, this.dx, this.dy);

  final double sx;
  final double sy;
  final double sw;
  final double sh;
  final double dx;
  final double dy;
}

/// 计算小人的 UV 分区（纯函数，不依赖 Flutter 渲染）。
///
/// - [back]：背面视图，手臂与腿左右互换（角色转身后的真实观感）；
/// - [slim]：Alex 细手臂，宽度 3px；
/// - [legacy32]：64×32 旧格式，左右臂/腿共用同一套贴图。
List<SkinFigurePart> skinFigureParts({
  required bool back,
  required bool slim,
  bool legacy32 = false,
}) {
  final parts = <SkinFigurePart>[];

  void part(int sx, int sy, int sw, int sh, double dxPx, double dyPx) {
    parts.add(
      SkinFigurePart(
        sx.toDouble(),
        sy.toDouble(),
        sw.toDouble(),
        sh.toDouble(),
        dxPx,
        dyPx,
      ),
    );
  }

  // 头、身体（正面 / 背面 UV）。目标坐标是 80×160 画布上的最终像素。
  part(back ? 24 : 8, 8, 8, 8, 20, 0);
  part(back ? 32 : 20, 20, 8, 12, 20, 40);

  final armW = slim ? 3 : 4;
  // 手臂：背面时左右互换；slim 用 3px 宽（15px 显示）在原 20px 槽内居中。
  final double sideSlot = slim ? 2.5 : 0;
  final double otherSlot = slim ? 62.5 : 60;
  if (legacy32) {
    final armSx = back ? 52 : 44;
    part(armSx, 20, armW, 12, sideSlot, 40);
    part(armSx, 20, armW, 12, otherSlot, 40);
  } else if (back) {
    // 屏幕左臂 = 角色左臂背面；屏幕右臂 = 角色右臂背面
    part(slim ? 46 : 44, 52, armW, 12, sideSlot, 40);
    part(slim ? 54 : 52, 20, armW, 12, otherSlot, 40);
  } else {
    // 屏幕左臂 = 角色右臂正面；屏幕右臂 = 角色左臂正面
    part(slim ? 46 : 44, 20, armW, 12, sideSlot, 40);
    part(slim ? 38 : 36, 52, armW, 12, otherSlot, 40);
  }

  // 腿：背面时左右互换；64×32 共用同一条腿的贴图。
  if (legacy32) {
    final legSx = back ? 12 : 4;
    part(legSx, 20, 4, 12, 20, 100);
    part(legSx, 20, 4, 12, 40, 100);
  } else if (back) {
    part(28, 52, 4, 12, 20, 100);
    part(12, 20, 4, 12, 40, 100);
  } else {
    part(4, 20, 4, 12, 20, 100);
    part(20, 52, 4, 12, 40, 100);
  }

  return parts;
}

/// 用皮肤贴图拼出小人的 CustomPainter。
class SkinFigurePainter extends CustomPainter {
  const SkinFigurePainter(
    this.skin, {
    this.back = false,
    this.slim = false,
    this.legacy32 = false,
  });

  final ui.Image? skin;
  final bool back;
  final bool slim;
  final bool legacy32;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(
      Offset.zero & size,
      Paint()..color = const Color(0x0A000000),
    );
    final img = skin;
    if (img == null) return;

    final scale = size.width / kFigureWidth;
    for (final p in skinFigureParts(back: back, slim: slim, legacy32: legacy32)) {
      // 越界的 UV（例如 64×32 贴图没有左臂区域）跳过，避免整块绘制失败。
      if (p.sx + p.sw > img.width || p.sy + p.sh > img.height) continue;
      canvas.drawImageRect(
        img,
        ui.Rect.fromLTWH(p.sx, p.sy, p.sw, p.sh),
        ui.Rect.fromLTWH(
          p.dx * scale,
          p.dy * scale,
          p.sw * _kUnit * scale,
          p.sh * _kUnit * scale,
        ),
        Paint()..filterQuality = ui.FilterQuality.none,
      );
    }
  }

  @override
  bool shouldRepaint(covariant SkinFigurePainter old) =>
      old.skin != skin ||
      old.back != back ||
      old.slim != slim ||
      old.legacy32 != legacy32;
}

/// 皮肤图片解码缓存。文件按修改时间区分，重新导入同名文件会重新解码。
class SkinPreviewImages {
  static final Map<String, Future<ui.Image?>> _cache = {};

  static Future<ui.Image?> fromFile(String path) {
    final f = File(path);
    if (!f.existsSync()) return Future.value(null);
    final mtime = f.statSync().modified.microsecondsSinceEpoch;
    return _cache.putIfAbsent('file:$path:$mtime', () async {
      try {
        return await _decode(f.readAsBytesSync());
      } catch (_) {
        return null;
      }
    });
  }

  static Future<ui.Image?> fromAsset(String path) => _cache.putIfAbsent(
        'asset:$path',
        () async {
          try {
            return await _decode((await rootBundle.load(path)).buffer.asUint8List());
          } catch (_) {
            return null;
          }
        },
      );

  static Future<ui.Image?> fromBytes(Uint8List bytes, String key) =>
      _cache.putIfAbsent('bytes:$key', () async {
        try {
          return await _decode(bytes);
        } catch (_) {
          return null;
        }
      });

  static Future<ui.Image?> _decode(Uint8List bytes) async {
    final codec = await ui.instantiateImageCodec(bytes);
    return (await codec.getNextFrame()).image;
  }

  /// 缓存过多时清理（皮肤库频繁增删时防止无限增长）。
  static void trim({int max = 200}) {
    if (_cache.length <= max) return;
    _cache.clear();
  }

  @visibleForTesting
  static void clearCacheForTesting() => _cache.clear();
}

/// 单个小人预览 widget：传 filePath / assetPath / bytes 三者之一。
class SkinFigure extends StatefulWidget {
  const SkinFigure({
    super.key,
    this.filePath,
    this.assetPath,
    this.bytes,
    this.cacheKey,
    this.model = SkinModel.classic,
    this.back = false,
    this.width = 64,
    this.height = 128,
  });

  final String? filePath;
  final String? assetPath;
  final Uint8List? bytes;
  final String? cacheKey;
  final SkinModel model;
  final bool back;
  final double width;
  final double height;

  @override
  State<SkinFigure> createState() => _SkinFigureState();
}

class _SkinFigureState extends State<SkinFigure> {
  ui.Image? _image;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(covariant SkinFigure old) {
    super.didUpdateWidget(old);
    if (old.filePath != widget.filePath ||
        old.assetPath != widget.assetPath ||
        old.bytes != widget.bytes ||
        old.cacheKey != widget.cacheKey) {
      _load();
    }
  }

  Future<void> _load() async {
    Future<ui.Image?>? future;
    if (widget.filePath != null) {
      future = SkinPreviewImages.fromFile(widget.filePath!);
    } else if (widget.assetPath != null) {
      future = SkinPreviewImages.fromAsset(widget.assetPath!);
    } else if (widget.bytes != null) {
      future = SkinPreviewImages.fromBytes(widget.bytes!, widget.cacheKey ?? '${widget.bytes!.length}');
    }
    final img = future == null ? null : await future;
    if (mounted) setState(() => _image = img);
  }

  @override
  Widget build(BuildContext context) {
    final c = McColors.of(context);
    return SizedBox(
      width: widget.width,
      height: widget.height,
      child: _image == null
          ? Icon(Icons.person_outline, size: widget.width * 0.7, color: c.muted)
          : CustomPaint(
              painter: SkinFigurePainter(
                _image,
                back: widget.back,
                slim: widget.model == SkinModel.slim,
                legacy32: _image!.height <= 32,
              ),
            ),
    );
  }
}

/// 大图预览弹窗：并排显示正面/背面小人，下方是原始展开贴图。
Future<void> showSkinPreviewDialog({
  required BuildContext context,
  required String name,
  required SkinModel model,
  String? filePath,
  String? assetPath,
  Uint8List? bytes,
  String? cacheKey,
}) {
  final c = McColors.of(context);
  return showDialog<void>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text('皮肤预览 · $name'),
      content: SingleChildScrollView(
        child: SizedBox(
          width: 280,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Text(
                '${model.label} · 正面 / 背面',
                style: TextStyle(fontSize: 12, color: c.muted),
              ),
              const SizedBox(height: 10),
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  SkinFigure(
                    filePath: filePath,
                    assetPath: assetPath,
                    bytes: bytes,
                    cacheKey: cacheKey,
                    model: model,
                    width: 96,
                    height: 192,
                  ),
                  const SizedBox(width: 24),
                  SkinFigure(
                    filePath: filePath,
                    assetPath: assetPath,
                    bytes: bytes,
                    cacheKey: cacheKey,
                    model: model,
                    back: true,
                    width: 96,
                    height: 192,
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Text('原始贴图（64×64 展开图）', style: TextStyle(fontSize: 12, color: c.muted)),
              const SizedBox(height: 6),
              Container(
                width: 128,
                height: 128,
                padding: const EdgeInsets.all(4),
                decoration: BoxDecoration(
                  color: c.card2,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: c.line2),
                ),
                clipBehavior: Clip.antiAlias,
                child: _textureImage(
                  c,
                  filePath: filePath,
                  assetPath: assetPath,
                  bytes: bytes,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                '预览为本地渲染，进游戏后光照与模型细节略有差异。',
                style: TextStyle(fontSize: 11, color: c.muted),
                textAlign: TextAlign.center,
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('关闭')),
      ],
    ),
  );
}

Widget _textureImage(
  McColors c, {
  String? filePath,
  String? assetPath,
  Uint8List? bytes,
}) {
  if (filePath != null && File(filePath).existsSync()) {
    return Image.file(
      File(filePath),
      fit: BoxFit.contain,
      filterQuality: FilterQuality.none,
      errorBuilder: (_, _, _) => Icon(Icons.broken_image_outlined, color: c.muted),
    );
  }
  if (assetPath != null) {
    return Image.asset(
      assetPath,
      fit: BoxFit.contain,
      filterQuality: FilterQuality.none,
      errorBuilder: (_, _, _) => Icon(Icons.broken_image_outlined, color: c.muted),
    );
  }
  if (bytes != null) {
    return Image.memory(
      bytes,
      fit: BoxFit.contain,
      filterQuality: FilterQuality.none,
      errorBuilder: (_, _, _) => Icon(Icons.broken_image_outlined, color: c.muted),
    );
  }
  return Icon(Icons.person_outline, size: 40, color: c.muted);
}
