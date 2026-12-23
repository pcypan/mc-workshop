/// 皮肤预览：把 64×64 / 64×128 / 64×32 贴图拼成 Minecraft 小人（正面/背面）。
///
/// 供皮肤管理页的卡片与弹窗共用。UV 分区是纯函数，便于单测；
/// 图片解码带缓存，按文件修改时间区分，重新导入同名文件也会刷新。
library;

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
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
  bool outer = false,
}) {
  if (outer) return _outerFigureParts(back: back, slim: slim);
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

/// 外层（帽子/头发/夹克/袖子/裤腿）的 UV 分区。
///
/// 外层块起点：头 x+32、身 y+16、右臂/腿 y+16、左臂 x+16、左腿 x-16。
/// 绘制时叠在内层之上、四边各外扩约半个像素（这里放大到 6 逻辑像素/单位，
/// 内层 5），透明像素自动露出内层——与游戏里外层模型的行为一致。
List<SkinFigurePart> _outerFigureParts({required bool back, required bool slim}) {
  final parts = <SkinFigurePart>[];
  void part(int sx, int sy, int sw, int sh, double dxPx, double dyPx) {
    parts.add(SkinFigurePart(
      sx.toDouble(), sy.toDouble(), sw.toDouble(), sh.toDouble(), dxPx, dyPx));
  }

  // 头外层：右(32,8) 正(40,8) 左(48,8) 背(56,8)，顶(40,0) 底(48,0)。
  part(back ? 56 : 40, 8, 8, 8, 19.5, -0.5);

  // 身外层：右(16,36) 正(20,36) 左(28,36) 背(32,36)。
  part(back ? 32 : 20, 36, 8, 12, 19.5, 39.5);

  // 右臂外层块 (40,32)：正(44,36) 背(52,36)；左臂外层块 (48,48)：正(52,52) 背(60,52)。
  // 与内层同样：正面看屏幕左臂=角色右臂、背面看屏幕左臂=角色左臂。
  final armW = slim ? 3 : 4;
  final double sideSlot = slim ? 1.5 : -0.5;
  final double otherSlot = slim ? 62.5 : 60.5;
  if (back) {
    part(slim ? 56 : 60, 52, armW, 12, sideSlot, 39.5); // 左臂背
    part(slim ? 50 : 52, 36, armW, 12, otherSlot, 39.5); // 右臂背
  } else {
    part(slim ? 46 : 44, 36, armW, 12, sideSlot, 39.5); // 右臂正
    part(slim ? 54 : 52, 52, armW, 12, otherSlot, 39.5); // 左臂正
  }

  // 右腿外层块 (0,32)：正(4,36) 背(12,36)；左腿外层块 (0,48)：正(4,52) 背(12,52)。
  if (back) {
    part(12, 52, 4, 12, 19.5, 99.5); // 左腿背
    part(12, 36, 4, 12, 39.5, 99.5); // 右腿背
  } else {
    part(4, 36, 4, 12, 19.5, 99.5); // 右腿正
    part(4, 52, 4, 12, 39.5, 99.5); // 左腿正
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
    this.showOuter = false,
    this.backdrop = true,
    this.devicePixelRatio = 1.0,
  });

  final ui.Image? skin;
  final bool back;
  final bool slim;
  final bool legacy32;

  /// 是否叠加外层（帽子/外套）。内置皮肤库默认关闭，AI 生成预览打开。
  final bool showOuter;

  /// 是否在小人底下铺一层 4% 黑的底。放在自带底色的卡片里会变成一块灰板，
  /// 皮肤库卡片因此传 false，让卡片自己的「舞台」背景露出来。
  final bool backdrop;

  /// 设备像素比。拼图时把每块分区的**边界**对齐到整设备像素，否则
  /// 80×160 逻辑画布缩到卡片尺寸后（例如 68/80 = 0.85）每块分区的
  /// 左边界都落在半个像素上，相邻分区各自被 nearest 采样成不同的
  /// 4/5px 块宽，接缝错位 + 细节丢格，整张皮肤看上去「颜色发脏」。
  final double devicePixelRatio;


  @override
  void paint(Canvas canvas, Size size) {
    if (backdrop) {
      canvas.drawRect(
        Offset.zero & size,
        Paint()..color = const Color(0x0A000000),
      );
    }
    final img = skin;
    if (img == null) return;

    final dpr = devicePixelRatio > 0 ? devicePixelRatio : 1.0;
    double snap(double v) => (v * dpr).roundToDouble() / dpr;

    final scale = size.width / kFigureWidth;
    final paint = Paint()..filterQuality = ui.FilterQuality.none;

    void drawParts(List<SkinFigurePart> parts, double unit) {
      for (final p in parts) {
        // 越界的 UV（例如 64×32 贴图没有左臂区域）跳过，避免整块绘制失败。
        if (p.sx + p.sw > img.width || p.sy + p.sh > img.height) continue;
        // 边界单独取整：相邻分区共享同一个边界值，取整后仍然重合，不会漏缝。
        final left = snap(p.dx * scale);
        final top = snap(p.dy * scale);
        canvas.drawImageRect(
          img,
          ui.Rect.fromLTWH(p.sx, p.sy, p.sw, p.sh),
          ui.Rect.fromLTRB(
            left,
            top,
            snap((p.dx + p.sw * unit) * scale),
            snap((p.dy + p.sh * unit) * scale),
          ),
          paint,
        );
      }
    }

    drawParts(skinFigureParts(back: back, slim: slim, legacy32: legacy32), _kUnit);
    // 外层叠在内层之上、略大一圈；透明像素露出内层。
    if (showOuter && !legacy32 && img.width >= 64 && img.height >= 64) {
      drawParts(_outerFigureParts(back: back, slim: slim), 6);
    }
  }

  @override
  bool shouldRepaint(covariant SkinFigurePainter old) =>
      old.skin != skin ||
      old.back != back ||
      old.slim != slim ||
      old.legacy32 != legacy32 ||
      old.showOuter != showOuter ||
      old.backdrop != backdrop ||
      old.devicePixelRatio != devicePixelRatio;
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
    this.showOuter = false,
    this.width = 64,
    this.height = 128,
    this.backdrop = true,
  });

  final String? filePath;
  final String? assetPath;
  final Uint8List? bytes;
  final String? cacheKey;
  final SkinModel model;
  final bool back;

  /// 叠加外层配件（帽子/外套）；AI 生成皮肤需要，内置皮肤库默认关闭。
  final bool showOuter;
  final double width;
  final double height;

  /// 小人底下的 4% 黑底；自带背景的容器里关掉它。
  final bool backdrop;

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
    final dpr = MediaQuery.maybeOf(context)?.devicePixelRatio ?? 1.0;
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
                showOuter: widget.showOuter,
                backdrop: widget.backdrop,
                devicePixelRatio: dpr,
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

